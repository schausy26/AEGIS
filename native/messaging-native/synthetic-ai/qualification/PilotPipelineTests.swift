import Darwin
import Foundation

#if !AEGIS_MODEL_FIXTURE || AEGIS_QUALIFICATION_REAL
#error("The offline pilot test requires a mock guardian and mock worker.")
#endif

// Both connected endpoints belong to this signed test process. Use a named
// socket so the kernel supplies the same peer credentials as in the pilot.
@main
struct PilotPipelineTests {
    // The suite is sequential. Only the signed mock build links this type.
    static let pressureSize = MemoryLayout<Int32>.size
    static var pressureReading: (status: Int32, size: Int, level: Int32) = (0, pressureSize, 1)

    private static var runtime: (path: String, node: stat)?

    static func captureRuntime(_ path: String) {
        runtime = nil
        guard path.hasPrefix("/tmp/" + RuntimeAdmission.prefix),
              !path.dropFirst("/tmp/".count).contains("/"),
              let node = try? FixtureWire.inspect(path, type: S_IFDIR, mode: 0o700, owner: 501)
        else { return }
        runtime = (path, node)
    }

    // Only remove the exact fixture after the guardian has removed model.sock.
    // Never sweep /tmp or recursively remove unexpected runtime contents.
    static func verifyBlockedAdmissionAndRecover() throws {
        guard let runtime else { throw FixtureError.cleanupFailed }
        let path = runtime.path
        let current = try FixtureWire.inspect(path, type: S_IFDIR, mode: 0o700, owner: 501)
        guard FixtureWire.sameNode(runtime.node, current),
              try FileManager.default.contentsOfDirectory(atPath: path) == ["cleanup-blocker"]
        else { throw FixtureError.cleanupFailed }
        let blocker = path + "/cleanup-blocker"
        _ = try FixtureWire.inspect(blocker, type: S_IFDIR, mode: 0o700, owner: 501)
        let admission = Result { try RuntimeAdmission.acquire() }
        if case .success(let fd) = admission { close(fd) }
        guard rmdir(blocker) == 0, rmdir(path) == 0 else { throw FixtureError.cleanupFailed }
        guard case .failure(InferenceError.recoveryRequired) = admission else {
            throw FixtureError.unexpectedResult
        }
    }

    static func main() {
        do { try run() }
        catch { FixtureWire.log("pilot_pipeline_failed", FixtureWire.category(error)); exit(1) }
    }

    static func run() throws {
        try FixtureWire.requireAccount(501)
        guard !FixtureConfig.crossAccount, CommandLine.arguments.count == 2 else {
            throw FixtureError.invalidInvocation
        }
        let pin = CommandLine.arguments[1]
        _ = try FixtureWire.inspect(FixtureConfig.stage, type: S_IFDIR, mode: 0o700, owner: 501)
        let listener = try FixtureWire.openSocket()
        defer { close(listener) }
        var address = try AuthenticatedTransport.address(FixtureConfig.socket)
        let previous = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previous)
        guard bound == 0 else { throw TransportError.socketFailure }
        func inspect() throws -> stat {
            try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: 501)
        }
        let original = try inspect()
        let suite = Result {
            guard listen(listener, 1) == 0 else { throw TransportError.socketFailure }
            // Failed and short reads must refuse even if the result buffer looks admissible.
            pressureReading = (-1, pressureSize, 1)
            try exchange(listener, pin, "failed-read", refusal: "step=pressureQuery reason=process")
            pressureReading = (0, pressureSize - 1, 2)
            try exchange(listener, pin, "short-read", refusal: "step=pressureQuery reason=process")
            for level: Int32 in [4, 0, -1, 3, 5, 6, 8, .max] {
                pressureReading = (0, pressureSize, level)
                try exchange(listener, pin, "pressure-fixture", refusal: "step=pressureGate reason=process")
            }
            for level: Int32 in [1, 2] {
                pressureReading = (0, pressureSize, level)
                try exchange(listener, pin, "valid-reply-fixture", refusal: nil)
            }
            print("PASS pressure admission normal and warning, refusal critical, mixed, unknown and invalid reads")
            try exchange(listener, pin, "empty-token-fixture", refusal: "step=tokenize reason=frame",
                         timing: ["tokenize", "cleanup"])
            try exchange(listener, pin, "long-reply-fixture", refusal: "step=encodeReply reason=response_size")
            try exchange(listener, pin, "empty-token-fixture-dual",
                         refusal: "step=tokenize reason=frame cleanup_reason=recovery_required",
                         timing: ["guardian", "handshake", "tokenize", "cleanup"], retire: true)
            print("PASS dual failure, retirement, blocked admission, verified fixture recovery and zero reply bytes")
            try simulateConversation(pin: pin)
            try simulateAuthenticationFailure()
            try simulateInferenceTimeout(pin: pin)
        }
        guard try FixtureWire.sameNode(original, inspect()), unlink(FixtureConfig.socket) == 0
        else { throw FixtureError.cleanupFailed }
        try suite.get()
        print("PASS signed mock pilot pressure gate, tokenizer, token-array completion, UTF-8 bounds, correlation and cleanup")
    }

    static func exchange(_ listener: Int32, _ pin: String, _ prompt: String, refusal: String?,
                         timing: [String] = [], retire: Bool = false) throws {
        let client = try FixtureWire.openSocket()
        defer { close(client) }
        let by = AuthenticatedTransport.deadline(seconds: 3)
        try FixtureWire.connect(client, until: by)
        try AuthenticatedTransport.ready(listener, events: Int16(POLLIN), deadline: by)
        let server = accept(listener, nil, nil)
        guard server >= 0 else { throw TransportError.socketFailure }
        defer { close(server) }
        try AuthenticatedTransport.authenticate(client, uid: 501, hash: pin)
        let request = ContextWire.Request(id: RequestCorrelation.newID(), prompt: prompt, history: [],
                                          deadline: AuthenticatedTransport.deadline(seconds: 45))
        try AuthenticatedTransport.writeFrame(client, data: ContextWire.encode(request))
        let diagnostic = PilotDiagnostic()
        runtime = nil
        let result = Result {
            if retire {
                try PilotBackend.handle(server, clientPin: pin, diagnostic: diagnostic)
            } else {
                try PilotBackend.serve(server, clientPin: pin, diagnostic: diagnostic)
            }
        }
        if retire {
            try verifyBlockedAdmissionAndRecover()
            guard case .failure(InferenceError.recoveryRequired) = result else {
                throw FixtureError.unexpectedResult
            }
        }
        switch result {
        case .failure(let error):
            let record = diagnostic.refusal(error)
            let timings = diagnostic.timings()
            if !retire { print(record); print(timings) }
            guard let refusal, record == "phase25 stage=request result=REFUSED " + refusal,
                  timing.allSatisfy({ timingValue(timings, $0) != nil }),
                  diagnostic.retires(after: error) == retire,
                  !retire || (timingValue(timings, "generation") == nil && timingValue(timings, "encode") == nil),
                  timingValue(timings, "write") == nil,
                  shutdown(server, SHUT_WR) == 0, try AuthenticatedTransport.readFrame(client).isEmpty
            else { throw FixtureError.unexpectedResult }
        case .success:
            let frame = try AuthenticatedTransport.readFrame(client)
            guard refusal == nil,
                  try ContextWire.answer(frame, matches: request.id) == String(repeating: "é", count: 48)
            else { throw FixtureError.unexpectedResult }
        }
        // This also rejects a leaked runtime directory or held admission lock.
        close(try RuntimeAdmission.acquire())
    }

    static func timingValue(_ record: String, _ name: String) -> Int? {
        record.split(separator: " ").first { $0.hasPrefix(name + "=") }
            .flatMap { Int($0.dropFirst(name.count + 1)) }
    }

    // The session simulation reuses the real route, replay ledger, context
    // wire, handler, guardian and mock worker. It records only fixed event
    // categories, prompts and answers, all synthetic.
    static let simulatedSender = "+16125550123"

    final class SessionCapture {
        private let lock = NSLock()
        private var bodies: [(String, String)] = []
        private var audit: [SyntheticMessagingRoute.Event] = []
        private var inference: [(prompt: String, history: Int)] = []
        private var refusals: [(line: String, timings: String)] = []
        private var retiring = false

        var sent: [(String, String)] { lock.withLock { bodies } }
        var events: [SyntheticMessagingRoute.Event] { lock.withLock { audit } }
        var inferred: [(prompt: String, history: Int)] { lock.withLock { inference } }
        var failures: [(line: String, timings: String)] { lock.withLock { refusals } }
        var retires: Bool { lock.withLock { retiring } }

        func record(_ event: SyntheticMessagingRoute.Event) {
            lock.withLock { audit.append(event) }
        }

        func send(_ recipient: String, _ body: String,
                  _ deadline: DispatchTime? = nil) -> SyntheticMessagingRoute.Submission {
            lock.withLock { bodies.append((recipient, body)) }
            return .submitted
        }

        func note(prompt: String, history: [SyntheticConversationExchange]) {
            lock.withLock { inference.append((prompt, history.count)) }
        }

        func note(refusal: String, timings: String, retires: Bool) {
            lock.withLock {
                refusals.append((refusal, timings))
                retiring = retiring || retires
            }
        }

        func wait(for event: SyntheticMessagingRoute.Event, count: Int = 1,
                  timeout: Double = 20) throws {
            let deadline = DispatchTime.now() + .milliseconds(Int(timeout * 1_000))
            while events.filter({ $0 == event }).count < count {
                guard DispatchTime.now() < deadline else { throw FixtureError.unexpectedResult }
                usleep(10_000)
            }
        }
    }

    static func simulateConversation(pin: String) throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = SessionCapture()
            let route = SyntheticMessagingRoute(
                approvedSender: simulatedSender,
                replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { prompt, history, budget in
                    capture.note(prompt: prompt, history: history)
                    return try simulateInference(pin: pin, prompt: prompt, history: history,
                                                 budget: budget, capture: capture)
                },
                fakeSend: capture.send, record: capture.record)
            func send(_ guid: String, _ body: String, sender: String = simulatedSender) {
                route.receive(MessageCandidate(guid: guid, sender: sender, service: "iMessage",
                    fromMe: 0, chatCount: 1, participantCount: 1, chatIdentifier: sender,
                    participantMatches: true, body: body))
            }
            send("simulated-ping", MessagePolicy.command)
            try capture.wait(for: .pingSimulated)
            send("simulated-remember", "AEGIS ASK Remember fixture phrase cobalt")
            try capture.wait(for: .askSimulated)
            send("simulated-recall", "AEGIS ASK Recall the fixture phrase.")
            try capture.wait(for: .askSimulated, count: 2)
            send("simulated-follow-up", "AEGIS ASK Name the current subject.")
            try capture.wait(for: .askSimulated, count: 3)
            // The same GUID must not reach inference a second time.
            send("simulated-recall", "AEGIS ASK Recall the fixture phrase.")
            try capture.wait(for: .duplicate)
            send("simulated-unauthorized", "AEGIS ASK Recall the fixture phrase.", sender: "+16125550124")
            try capture.wait(for: .unauthorized)
            send("simulated-reset", "AEGIS ASK RESET")
            try capture.wait(for: .contextReset)
            send("simulated-recall-after-reset", "AEGIS ASK Recall the fixture phrase.")
            try capture.wait(for: .askSimulated, count: 4)

            guard capture.sent.map(\.1) == [MessagePolicy.reply, String(repeating: "é", count: 48),
                                            "cobalt", String(repeating: "é", count: 48),
                                            "No fixture phrase."],
                  capture.inferred.map(\.history) == [0, 1, 2, 0],
                  !capture.retires
            else { throw FixtureError.unexpectedResult }
            print("PASS simulated PING and ASK session, three-turn recall, duplicate, unauthorized sender and reset")
        }
    }

    static func simulateInference(pin: String, prompt: String,
                                  history: [SyntheticConversationExchange],
                                  budget: SyntheticInferenceBudget,
                                  capture: SessionCapture) throws -> String {
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw TransportError.socketFailure }
        defer { close(pair[0]); close(pair[1]) }
        let request = ContextWire.Request(id: RequestCorrelation.newID(), prompt: prompt, history: history,
                                          deadline: budget.callerDeadline.uptimeNanoseconds)
        try AuthenticatedTransport.authenticate(pair[1], uid: 501, hash: pin)
        try AuthenticatedTransport.writeFrame(pair[1], data: ContextWire.encode(request),
                                              until: budget.backendDeadline.uptimeNanoseconds)
        let diagnostic = PilotDiagnostic()
        do {
            try PilotBackend.serve(pair[0], clientPin: pin, diagnostic: diagnostic)
        } catch {
            let refusal = diagnostic.refusal(error)
            let timings = diagnostic.timings()
            print(refusal)
            print(timings)
            fflush(stdout)
            capture.note(refusal: refusal, timings: timings, retires: diagnostic.retires(after: error))
            throw error
        }
        let frame = try AuthenticatedTransport.readFrame(pair[1],
            timeoutSeconds: UInt64(SyntheticInferenceBudget.callerSeconds), until: budget.backendDeadline.uptimeNanoseconds)
        return try ContextWire.answer(frame, matches: request.id)
    }

    // A valid UID 501 peer with the wrong code hash must fail at authenticate.
    static func simulateAuthenticationFailure() throws {
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw TransportError.socketFailure }
        defer { close(pair[0]); close(pair[1]) }
        let diagnostic = PilotDiagnostic()
        var refused: Error?
        do {
            try PilotBackend.serve(pair[0], clientPin: String(repeating: "0", count: 40),
                                   diagnostic: diagnostic)
        } catch {
            refused = error
        }
        guard let failure = refused else { throw FixtureError.unexpectedResult }
        let line = diagnostic.refusal(failure)
        print(line)
        print(diagnostic.timings())
        fflush(stdout)
        guard line == "phase25 stage=request result=REFUSED step=authenticate reason=signature",
              timingValue(diagnostic.timings(), "auth") != nil,
              timingValue(diagnostic.timings(), "cleanup") == nil,
              timingValue(diagnostic.timings(), "write") == nil
        else { throw FixtureError.unexpectedResult }
        print("PASS simulated authentication failure with no model launch and no reply")
    }

    static func simulateInferenceTimeout(pin: String) throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = SessionCapture()
            let route = SyntheticMessagingRoute(
                approvedSender: simulatedSender,
                replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { prompt, history, budget in
                    capture.note(prompt: prompt, history: history)
                    return try simulateInference(pin: pin, prompt: prompt, history: history,
                                                 budget: budget, capture: capture)
                },
                fakeSend: capture.send, record: capture.record)
            route.receive(MessageCandidate(guid: "simulated-timeout", sender: simulatedSender,
                service: "iMessage", fromMe: 0, chatCount: 1, participantCount: 1,
                chatIdentifier: simulatedSender, participantMatches: true,
                body: "AEGIS ASK timeout-fixture"))
            try capture.wait(for: .mockFailed)
            guard capture.sent.isEmpty,
                  capture.failures.count == 1,
                  capture.failures[0].line ==
                    "phase25 stage=request result=REFUSED step=validateAnswer reason=timeout",
                  timingValue(capture.failures[0].timings, "generation") != nil,
                  timingValue(capture.failures[0].timings, "cleanup") != nil,
                  timingValue(capture.failures[0].timings, "encode") == nil,
                  timingValue(capture.failures[0].timings, "write") == nil,
                  !capture.retires,
                  close(try RuntimeAdmission.acquire()) == 0
            else { throw FixtureError.unexpectedResult }
            print("PASS simulated generation timeout, measured cleanup, no reply and reusable admission")
        }
    }
}

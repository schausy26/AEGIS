import Darwin
import Foundation

@main
struct FixtureClient {
    static func main() {
        do {
            try FixtureWire.requireAccount(FixtureConfig.clientUID)
            switch Array(CommandLine.arguments.dropFirst()) {
            case []: try suite()
            case ["--expect-refusal"]: try expectRefusal()
            default: throw FixtureError.invalidInvocation
            }
        } catch {
            FixtureWire.log("client_failed", FixtureWire.category(error))
            exit(1)
        }
    }

    private static func checkAccess() throws {
        _ = try FixtureWire.inspect(FixtureConfig.stage, type: S_IFDIR, mode: 0o700, owner: FixtureConfig.serverUID)
        _ = try FixtureWire.inspect(FixtureConfig.stage + "/server", type: S_IFREG, mode: 0o700, owner: FixtureConfig.serverUID)
        _ = try FixtureWire.inspect(FixtureConfig.stage + "/client", type: S_IFREG, mode: 0o700, owner: FixtureConfig.serverUID)
        _ = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: FixtureConfig.serverUID)
        if FixtureConfig.crossAccount {
            guard access(FixtureConfig.stage, X_OK) == 0, access(FixtureConfig.stage, R_OK | W_OK) != 0,
                  access(FixtureConfig.stage, R_OK) != 0, access(FixtureConfig.stage, W_OK) != 0,
                  access(FixtureConfig.stage + "/server", R_OK) == 0,
                  access(FixtureConfig.stage + "/server", X_OK) != 0, access(FixtureConfig.stage + "/server", W_OK) != 0,
                  access(FixtureConfig.stage + "/client", R_OK | X_OK) == 0, access(FixtureConfig.stage + "/client", W_OK) != 0,
                  access(FixtureConfig.socket, W_OK) == 0, access(FixtureConfig.socket, R_OK | X_OK) != 0,
                  access(FixtureConfig.socket, R_OK) != 0, access(FixtureConfig.socket, X_OK) != 0
            else { throw FixtureError.accessPolicy }
            FixtureWire.log("uid502_access_policy")
        }
    }

    private static func withServer<T>(until deadline: UInt64, _ use: (Int32) throws -> T) throws -> T {
        let before = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600,
                                             owner: FixtureConfig.serverUID)
        let fd = try FixtureWire.openSocket()
        defer { close(fd) }
        try FixtureWire.connect(fd, until: deadline)
        let after = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600,
                                            owner: FixtureConfig.serverUID)
        guard FixtureWire.sameNode(before, after) else { throw TransportError.unsafePath }
        try AuthenticatedTransport.authenticate(fd, uid: FixtureConfig.serverUID, hash: FixtureConfig.serverPin)
        return try use(fd)
    }

    private static func expectRefusal() throws {
        let deadline = AuthenticatedTransport.deadline(seconds: FixtureWire.operationLimit)
        try withServer(until: deadline) { fd in
            guard try FixtureWire.read(fd, until: deadline).isEmpty else { throw FixtureError.unexpectedResult }
        }
    }

    private static func exchange(prompt: String, until deadline: UInt64,
                                 controls: Bool = false, afterRequest: () -> Void = {}) throws -> String {
        try withServer(until: deadline) { fd in
            if controls {
                FixtureWire.log("client_authenticated")
                try FixtureWire.negativeIdentityControls(fd, uid: FixtureConfig.serverUID, hash: FixtureConfig.serverPin)
            }
            let id = try FixtureWire.request(fd, text: prompt, until: deadline)
            afterRequest()
            let (echo, text) = try ChatProtocol.decodeRequest(FixtureWire.read(fd, until: deadline))
            guard echo == id, text == SyntheticMessagingRoute.mockReply(prompt)
            else { throw FixtureError.unexpectedResult }
            return text
        }
    }

    private static func suite() throws {
        try checkAccess()
        try contextFrameControls()
        guard try FixtureWire.invoke(FixtureConfig.stage + "/unpinned-client", arguments: ["--expect-refusal"]) == 0
        else { throw FixtureError.unexpectedResult }
        FixtureWire.log("client_unpinned_peer_refused")
        _ = try exchange(prompt: FixtureWire.sample,
                         until: AuthenticatedTransport.deadline(seconds: FixtureWire.operationLimit), controls: true)
        FixtureWire.log("client_authenticated_exchange")

        try boundedConnection { fd, limit in
            try AuthenticatedTransport.writeFrame(fd, data: Data("invalid synthetic frame".utf8), until: limit)
            guard try FixtureWire.read(fd, until: limit) == FixtureWire.malformed else { throw FixtureError.unexpectedResult }
        }
        FixtureWire.log("client_malformed_refusal")
        try boundedConnection { fd, limit in
            // Leave the write side open and byte-free until the server timeout.
            guard try FixtureWire.read(fd, until: limit) == FixtureWire.timedOut else { throw FixtureError.unexpectedResult }
        }
        FixtureWire.log("client_received_timeout")

        // No request bytes are sent. The UID 502 process stays alive for the
        // next control so the server can resolve this disconnected peer.
        try boundedConnection { _, _ in }
        FixtureWire.log("client_disconnected")
        try boundedConnection { fd, limit in
            _ = try FixtureWire.request(fd, text: FixtureWire.timeout, until: limit)
            do {
                let deadline = (DispatchTime.now() + .milliseconds(200)).uptimeNanoseconds
                _ = try FixtureWire.read(fd, until: deadline)
                throw FixtureError.unexpectedResult
            } catch TransportError.timeout {
                FixtureWire.log("client_response_deadline")
            }
        }
        // Allow the bounded server withholding case to finish before taking
        // the Phase 2.1 route's shorter single-request budget.
        usleep(350_000)
        try exerciseRoute()
        let ended = DispatchTime.now() + .seconds(3)
        repeat {
            var entry = stat()
            if lstat(FixtureConfig.socket, &entry) != 0 && errno == ENOENT {
                FixtureWire.log("client_socket_absent")
                FixtureWire.log("client_suite")
                return
            }
            usleep(10_000)
        } while DispatchTime.now() < ended
        throw FixtureError.cleanupFailed
    }

    private static func contextFrameControls() throws {
        let id = RequestCorrelation.newID()
        let valid = try ContextWire.encode(ContextWire.Reply(id: id, answer: "fixture", cleanupConfirmed: true))
        guard try ContextWire.answer(valid, matches: id) == "fixture" else { throw FixtureError.unexpectedResult }
        let unclean = try ContextWire.encode(ContextWire.Reply(id: id, answer: "fixture", cleanupConfirmed: false))
        for (frame, expected) in [(valid, "INVALID"), (unclean, id)] {
            do {
                _ = try ContextWire.answer(frame, matches: expected)
                throw FixtureError.unexpectedResult
            } catch TransportError.invalidFrame {}
        }
        let now = DispatchTime.now()
        let expired = ContextWire.Request(id: id, prompt: "fixture", history: [], deadline: now.uptimeNanoseconds)
        do {
            _ = try ContextWire.encode(expired, now: now)
            throw FixtureError.unexpectedResult
        } catch TransportError.timeout {}
        let invalidHistory = ContextWire.Request(id: id, prompt: "fixture",
            history: [SyntheticConversationExchange(user: "<|start|>", assistant: "fixture")],
            deadline: (now + .seconds(45)).uptimeNanoseconds)
        do {
            _ = try ContextWire.encode(invalidHistory, now: now)
            throw FixtureError.unexpectedResult
        } catch TransportError.invalidFrame {}
        FixtureWire.log("client_context_frame_controls")
    }

    private static func boundedConnection(_ use: (Int32, UInt64) throws -> Void) throws {
        let limit = AuthenticatedTransport.deadline(seconds: FixtureWire.operationLimit)
        try withServer(until: limit) { fd in try use(fd, limit) }
    }

    private static func exerciseRoute() throws {
        let firstWritten = DispatchSemaphore(value: 0)
        let replySeen = DispatchSemaphore(value: 0)
        let capture = ReplyCapture()
        var fixturePath: String?
        try SyntheticReplayFixture.withLedger { folder in
            fixturePath = folder.path
            let sender = "+16125550123"
            let route = SyntheticMessagingRoute(
                approvedSender: sender, replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { prompt, _, budget in
                    try exchange(prompt: prompt, until: budget.callerDeadline.uptimeNanoseconds, afterRequest: { firstWritten.signal() })
                },
                fakeSend: { recipient, body, _ in
                    capture.send(recipient: recipient, body: body, expected: sender)
                    return .submitted
                },
                record: { event in
                    switch event {
                    case .askSimulated, .askExpired, .mockFailed, .invalidReply, .replayInvalidated:
                        replySeen.signal()
                    default: break
                    }
                    capture.record(event)
                }
            )
            func candidate(_ guid: String, _ body: String) -> MessageCandidate {
                MessageCandidate(guid: guid, sender: sender, service: "iMessage", fromMe: 0,
                                 chatCount: 1, participantCount: 1, chatIdentifier: sender,
                                 participantMatches: true, body: body)
            }

            let pending = candidate("phase22-ask", "AEGIS ASK " + FixtureWire.pending)
            route.receive(pending)
            guard firstWritten.wait(timeout: .now() + .seconds(3)) == .success else { throw FixtureError.unexpectedResult }
            route.receive(candidate("phase22-ping", MessagePolicy.command))
            route.receive(candidate("phase22-busy", "AEGIS ASK local fixture contention"))
            guard capture.matches([MessagePolicy.reply]), capture.occurrences(of: .askBusy) == 1 else {
                throw FixtureError.unexpectedResult
            }
            FixtureWire.log("client_ping_while_pending")
            FixtureWire.log("client_local_slot_bounded")

            try boundedConnection { fd, limit in
                _ = try FixtureWire.request(fd, text: FixtureWire.parallel, until: limit)
                guard try FixtureWire.read(fd, until: limit) == FixtureWire.busy else { throw FixtureError.unexpectedResult }
            }
            FixtureWire.log("client_parallel_refusal")
            guard replySeen.wait(timeout: .now() + .seconds(3)) == .success else { throw FixtureError.unexpectedResult }
            route.receive(pending)
            guard capture.matches([MessagePolicy.reply, SyntheticMessagingRoute.mockReply("")]),
                  capture.occurrences(of: .askSimulated) == 1, capture.occurrences(of: .duplicate) == 1 else {
                throw FixtureError.unexpectedResult
            }
            FixtureWire.log("client_one_mock_reply_and_replay_refusal")
        }
        guard let fixturePath else { throw FixtureError.cleanupFailed }
        var entry = stat()
        guard lstat(fixturePath, &entry) != 0, errno == ENOENT else { throw FixtureError.cleanupFailed }
        FixtureWire.log("client_replay_cleanup")
        try exerciseContext()
    }

    private static func exerciseContext() throws {
        let complete = DispatchSemaphore(value: 0)
        let capture = ReplyCapture()
        let sender = "+16125550123"
        try SyntheticReplayFixture.withLedger { folder in
            let route = SyntheticMessagingRoute(
                approvedSender: sender, replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { prompt, history, budget in
                    let request = ContextWire.Request(id: RequestCorrelation.newID(), prompt: prompt,
                        history: history, deadline: budget.callerDeadline.uptimeNanoseconds)
                    let authentication = min(budget.startupDeadline(from: .now()),
                        .now() + .seconds(SyntheticInferenceBudget.authenticationSeconds))
                    return try withServer(until: authentication.uptimeNanoseconds) { fd in
                        guard DispatchTime.now() < authentication else { throw TransportError.timeout }
                        let deadline = budget.backendDeadline.uptimeNanoseconds
                        try AuthenticatedTransport.writeFrame(fd, data: ContextWire.encode(request), until: deadline)
                        let response = try AuthenticatedTransport.readFrame(fd,
                            timeoutSeconds: UInt64(SyntheticInferenceBudget.callerSeconds), until: deadline)
                        return try ContextWire.answer(response, matches: request.id)
                    }
                },
                fakeSend: { recipient, body, _ in
                    capture.send(recipient: recipient, body: body, expected: sender)
                    return .submitted
                }, record: { event in
                    capture.record(event)
                    if event == .askSimulated || event == .mockFailed { complete.signal() }
                }
            )
            for (index, prompt) in [SyntheticMessagingRoute.rememberPrefix + "cobalt",
                                    SyntheticMessagingRoute.recallPrompt].enumerated() {
                route.receive(MessageCandidate(guid: "phase24-context-\(index)", sender: sender,
                    service: "iMessage", fromMe: 0, chatCount: 1, participantCount: 1,
                    chatIdentifier: sender, participantMatches: true, body: "AEGIS ASK " + prompt))
                guard complete.wait(timeout: .now() + .seconds(3)) == .success,
                      capture.occurrences(of: .askSimulated) == index + 1 else { throw FixtureError.unexpectedResult }
            }
            guard capture.matches(["Synthetic reply.", "cobalt"]) else { throw FixtureError.unexpectedResult }
        }
        FixtureWire.log("client_authenticated_context_recall")
    }

    private final class ReplyCapture {
        private let lock = NSLock()
        private var replies: [String] = []
        private var events: [SyntheticMessagingRoute.Event] = []
        private var correctRecipient = true

        func send(recipient: String, body: String, expected: String) {
            lock.withLock {
                correctRecipient = correctRecipient && recipient == expected
                replies.append(body)
            }
        }

        func record(_ event: SyntheticMessagingRoute.Event) {
            lock.withLock { events.append(event) }
        }

        func matches(_ expected: [String]) -> Bool {
            lock.withLock { correctRecipient && replies == expected }
        }

        func occurrences(of event: SyntheticMessagingRoute.Event) -> Int {
            lock.withLock { events.filter { $0 == event }.count }
        }
    }
}

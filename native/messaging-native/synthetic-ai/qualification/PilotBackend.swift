import Darwin
import Foundation

// Keep request data, raw errors, credentials and paths out of the launchd log.
final class PilotDiagnostic {
    enum Step: String {
        case configure, authenticate, readFrame, validateContext, pressureQuery, pressureGate
        case admission, guardianLaunch, guardianHandshake, modelStartup, tokenize, completion
        case validateAnswer, cleanup, encodeReply, writeReply
    }

    // Fixed phase names. Each value is an integer millisecond count derived
    // from the monotonic uptime clock. No request or reply content is logged.
    private static let phases: [(String, [Step])] = [
        ("auth", [.configure, .authenticate]),
        ("request", [.readFrame, .validateContext, .pressureQuery, .pressureGate]),
        ("admission", [.admission]),
        ("guardian", [.guardianLaunch]),
        ("handshake", [.guardianHandshake]),
        ("ready", [.modelStartup]),
        ("tokenize", [.tokenize]),
        ("generation", [.completion, .validateAnswer]),
        ("cleanup", [.cleanup]),
        ("encode", [.encodeReply]),
        ("write", [.writeReply]),
    ]

    private let clock: () -> UInt64
    private let started: UInt64
    private var lastMark: UInt64
    private var spent: [Step: UInt64] = [:]
    private(set) var failureStep: Step?
    private var failureReason: String?
    private var cleanupReason: String?
    private var recoveryRequired = false

    init(now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        let current = now()
        started = current
        lastMark = current
        clock = now
    }

    var step: Step = .configure {
        didSet {
            let now = clock()
            spent[oldValue, default: 0] += now - lastMark
            lastMark = now
        }
    }

    // Keep only allowlisted labels. A successful exchange has no failing step.
    func beginCleanup(_ failure: Error? = nil) {
        if let failure, step != .cleanup {
            failureReason = Self.category(of: failure)
            failureStep = step
        }
        step = .cleanup
    }

    func cleanupFailed(_ error: Error) {
        cleanupReason = Self.category(of: error)
        if case InferenceError.recoveryRequired = error { recoveryRequired = true }
    }

    func retires(after error: Error) -> Bool {
        if case InferenceError.recoveryRequired = error { return true }
        return recoveryRequired
    }

    /// Report completed phases and the open phase. Reading is side-effect free
    /// so a refusal can report the phase that failed.
    func timings(at now: UInt64? = nil) -> String {
        let stop = now ?? clock()
        var totals = spent
        totals[step, default: 0] += stop - lastMark
        let fields = Self.phases.compactMap { name, steps -> String? in
            guard steps.contains(where: { totals[$0] != nil }) else { return nil }
            let millis = steps.reduce(UInt64(0)) { $0 + (totals[$1] ?? 0) } / 1_000_000
            return "\(name)=\(millis)"
        }
        return "phase25 stage=request timings_ms " + fields.joined(separator: " ") +
            " total=\((stop - started) / 1_000_000)"
    }

    static func category(of error: Error) -> String {
        switch error {
        case PeerIdentityError.tokenUnavailable: return "audit_token"
        case PeerIdentityError.codeUnavailable: return "peer_code"
        case PeerIdentityError.invalidSignature: return "signature"
        case PeerIdentityError.invalidHash: return "pin"
        case TransportError.wrongPeer: return "peer"
        case TransportError.timeout: return "timeout"
        case TransportError.invalidFrame: return "frame"
        case TransportError.socketFailure: return "socket"
        case TransportError.unsafePath: return "path"
        case InferenceError.processFailed: return "process"
        case InferenceError.recoveryRequired: return "recovery_required"
        case InferenceError.invalidResponse: return "invalid_response"
        case InferenceError.responseTooLarge: return "response_size"
        case is DecodingError: return "decode"
        case is EncodingError: return "encode"
        default: return "other"
        }
    }

    func refusal(_ error: Error) -> String {
        let primary = failureReason ?? Self.category(of: error)
        var record = "phase25 stage=request result=REFUSED step=\((failureStep ?? step).rawValue)" +
            " reason=\(primary)"
        if failureStep != nil, let cleanupReason {
            record += " cleanup_reason=\(cleanupReason)"
        }
        return record
    }
}

#if !AEGIS_MODEL_FIXTURE
@main
#endif
struct PilotBackend {
    static func main() {
        do {
            try FixtureWire.requireAccount(FixtureConfig.serverUID)
            let args = Array(CommandLine.arguments.dropFirst())
            try QualifiedRunner.verifyOnDisk()
            if args == ["--check-runner"] {
                print("phase25 stage=on_disk_runner_pin result=PASS")
                return
            }
            guard args.count == 2, args[0] == "--approved-conversation",
                  args[1].utf8.count == 40, args[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  args[1] != String(repeating: "0", count: 40) else { throw FixtureError.invalidInvocation }
            try ReviewJobActivation.require(socketName: "Phase23Containment", path: FixtureConfig.activation)
            try listen(clientPin: args[1])
        } catch {
            print("phase25 stage=backend result=REFUSED_OR_STOPPED")
            exit(1)
        }
    }

    private static func listen(clientPin: String) throws {
        _ = try FixtureWire.inspect(FixtureConfig.stage, type: S_IFDIR, mode: 0o700, owner: 501)
        var prior = stat()
        guard lstat(FixtureConfig.socket, &prior) != 0, errno == ENOENT else { throw TransportError.unsafePath }
        let listener = try FixtureWire.openSocket()
        defer { close(listener) }
        var address = try AuthenticatedTransport.address(FixtureConfig.socket)
        let mask = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(mask)
        guard bound == 0 else { throw TransportError.socketFailure }
        let original = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: 501)
        let run = Result {
            guard try FixtureWire.invoke("/bin/chmod", arguments: ["+a", "user:AEGISaegis allow write",
                                                                   FixtureConfig.socket]) == 0,
                  Darwin.listen(listener, 1) == 0 else { throw TransportError.socketFailure }
            let current = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: 501)
            guard FixtureWire.sameNode(original, current) else { throw TransportError.unsafePath }
            print("phase25 stage=listen result=READY")
            fflush(stdout)
            for connection in 0..<4 {
                // Allow manual account handoff before the first connection.
                // Per-request deadlines start separately after accept.
                let idleSeconds: UInt64 = connection == 0 ? 900 : 300
                try AuthenticatedTransport.ready(listener, events: Int16(POLLIN),
                    deadline: AuthenticatedTransport.deadline(seconds: idleSeconds))
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { throw TransportError.socketFailure }
                defer { close(fd) }
                try handle(fd, clientPin: clientPin)
            }
        }
        let current = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: 501)
        guard FixtureWire.sameNode(original, current), unlink(FixtureConfig.socket) == 0 else {
            throw FixtureError.cleanupFailed
        }
        try run.get()
    }

    // A recovery-required refusal must escape the accept loop even when
    // the logged primary error is a nonfatal inference failure.
    static func handle(_ fd: Int32, clientPin: String, diagnostic: PilotDiagnostic = PilotDiagnostic()) throws {
        do {
            try serve(fd, clientPin: clientPin, diagnostic: diagnostic)
        } catch {
            let timings = diagnostic.timings()
            print(diagnostic.refusal(error))
            print(timings)
            fflush(stdout)
            if diagnostic.retires(after: error) { throw InferenceError.recoveryRequired }
        }
    }

    static func serve(_ fd: Int32, clientPin: String, diagnostic: PilotDiagnostic) throws {
        let authentication = DispatchTime.now() + .seconds(SyntheticInferenceBudget.authenticationSeconds)
        try AuthenticatedTransport.configure(fd)
        diagnostic.step = .authenticate
        try AuthenticatedTransport.authenticate(fd, uid: FixtureConfig.clientUID, hash: clientPin)
        guard DispatchTime.now() < authentication else { throw TransportError.timeout }
        diagnostic.step = .readFrame
        let frame = try AuthenticatedTransport.readFrame(fd, until: authentication.uptimeNanoseconds)
        diagnostic.step = .validateContext
        let request = try ContextWire.request(frame)
        diagnostic.step = .pressureQuery
        #if AEGIS_MODEL_FIXTURE && AEGIS_QUALIFICATION_REAL
        #error("Cannot use synthetic memory pressure with a real runner")
        #elseif AEGIS_MODEL_FIXTURE
        let (status, size, pressure) = PilotPipelineTests.pressureReading
        #else
        var pressure: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
        #endif
        guard status == 0, size == MemoryLayout<Int32>.size else { throw InferenceError.processFailed }
        diagnostic.step = .pressureGate
        // Admit only exact normal and warning levels. Critical, mixed and unknown values fail closed.
        guard pressure == 1 || pressure == 2 else { throw InferenceError.processFailed }
        let history = request.history.flatMap {
            [ConversationTurn(role: .user, text: $0.user), ConversationTurn(role: .assistant, text: $0.assistant)]
        }
        diagnostic.step = .admission
        let answer = try VerifiedLocalInference.generateText(prompt: request.prompt, history: history,
            startupTimeoutSeconds: UInt64(SyntheticInferenceBudget.startupSeconds),
            requestTimeoutSeconds: UInt64(SyntheticInferenceBudget.generationSeconds),
            until: request.budget.cleanupDeadline.uptimeNanoseconds,
            onLaunch: { _ in diagnostic.step = .modelStartup },
            onRequestWritten: { diagnostic.step = .validateAnswer },
            onGuardianLaunch: { _ in diagnostic.step = .guardianHandshake },
            onRuntimeDirectory: { directory in
                #if AEGIS_MODEL_FIXTURE
                PilotPipelineTests.captureRuntime(directory)
                #endif
                diagnostic.step = .guardianLaunch
            },
            onTokenizing: { diagnostic.step = .tokenize },
            onTokensReady: { diagnostic.step = .completion },
            onCleanup: { diagnostic.beginCleanup($0) },
            onCleanupFailure: { diagnostic.cleanupFailed($0) })
        diagnostic.step = .encodeReply
        // A model token can represent multiple bytes. Preserve the independent
        // wire limit and distinguish this refusal from invalid framing.
        guard answer.utf8.count <= SyntheticConversationContext.replyBytes else {
            throw InferenceError.responseTooLarge
        }
        let response = ContextWire.Reply(id: request.id, answer: answer, cleanupConfirmed: true)
        let encoded = try ContextWire.encode(response)
        diagnostic.step = .writeReply
        try AuthenticatedTransport.writeFrame(fd, data: encoded,
            until: request.budget.backendDeadline.uptimeNanoseconds)
        let timings = diagnostic.timings()
        print("phase25 stage=request result=CLEANUP_AND_RESPONSE_PASS")
        print(timings)
        fflush(stdout)
    }
}

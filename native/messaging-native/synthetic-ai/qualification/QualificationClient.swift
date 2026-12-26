import Darwin
import Foundation

@main
struct QualificationClient {
    static func main() {
        do {
            try FixtureWire.requireAccount(FixtureConfig.clientUID)
            let args = Array(CommandLine.arguments.dropFirst())
            #if AEGIS_MODEL_FIXTURE
            guard args.isEmpty || args == ["--expect-backend-failure"] else { throw FixtureError.invalidInvocation }
            #else
            guard args.isEmpty else { throw FixtureError.invalidInvocation }
            #endif
            try run(expectFailure: !args.isEmpty)
        } catch {
            print("phase23 stage=client result=\(FixtureWire.category(error))")
            exit(1)
        }
    }

    static func run(expectFailure: Bool) throws {
        let sent = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let reply = Capture()
        DispatchQueue.global().async {
            let result = Result { try exchange(sent: sent, expectFailure: expectFailure) }
            reply.store(result)
            done.signal()
        }

        guard sent.wait(timeout: .now() + .seconds(6)) == .success else { throw TransportError.timeout }
        var fixtureFolder: String?
        try SyntheticReplayFixture.withLedger { folder in
            fixtureFolder = folder.path
            let sender = "+16125550123"
            let route = SyntheticMessagingRoute(
                approvedSender: sender, replay: try ProtectedState(folder: folder.path),
                fakeSend: { recipient, body, _ in
                    guard recipient == sender && body == MessagePolicy.reply else { return .failed }
                    reply.notePing()
                    return .submitted
                }, record: { _ in }
            )
            if !expectFailure {
                guard reply.read() == nil else { throw FixtureError.unexpectedResult }
            }
            route.receive(MessageCandidate(guid: "phase23-synthetic-ping", sender: sender, service: "iMessage",
                                           fromMe: 0, chatCount: 1, participantCount: 1,
                                           chatIdentifier: sender, participantMatches: true, body: MessagePolicy.command))
            guard reply.pings() == 1 else { throw FixtureError.unexpectedResult }
            print("phase23 stage=synthetic_ping result=PASS")
        }
        var entry = stat()
        guard let fixtureFolder, lstat(fixtureFolder, &entry) != 0, errno == ENOENT else {
            throw FixtureError.cleanupFailed
        }
        print("phase23 stage=client_replay_cleanup result=PASS")
        guard done.wait(timeout: .now() + .seconds(185)) == .success,
              let result = reply.read() else { throw TransportError.timeout }
        if let metrics = try result.get() {
            guard !expectFailure, metrics.completions.count == 3, metrics.networkSamples == 4 else {
                throw FixtureError.unexpectedResult
            }
            metrics.report()
            print("phase23 stage=client_suite result=PASS")
        } else {
            guard expectFailure else { throw FixtureError.unexpectedResult }
            print("phase23 stage=client_observed_backend_failure result=PASS")
        }
    }

    private static func exchange(sent: DispatchSemaphore, expectFailure: Bool) throws -> QualificationMeasurements? {
        _ = try FixtureWire.inspect(FixtureConfig.stage, type: S_IFDIR, mode: 0o700, owner: FixtureConfig.serverUID)
        let original = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: FixtureConfig.serverUID)
        let fd = try FixtureWire.openSocket()
        defer { close(fd) }
        let deadline = AuthenticatedTransport.deadline(seconds: 185)
        try FixtureWire.connect(fd, until: deadline)
        let current = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: FixtureConfig.serverUID)
        guard FixtureWire.sameNode(original, current) else { throw TransportError.unsafePath }
        try AuthenticatedTransport.authenticate(fd, uid: FixtureConfig.serverUID, hash: FixtureConfig.serverPin)
        print("phase23 stage=client_authenticated result=PASS")
        let id = try FixtureWire.request(fd, text: FixtureConfig.control, until: deadline)
        sent.signal()
        let frame = try AuthenticatedTransport.readFrame(fd, timeoutSeconds: 185, until: deadline)
        if expectFailure {
            guard frame.isEmpty else { throw FixtureError.unexpectedResult }
            return nil
        }
        let (echo, payload) = try ChatProtocol.decodeRequest(frame)
        guard echo == id else { throw TransportError.invalidFrame }
        return try JSONDecoder().decode(QualificationMeasurements.self, from: Data(payload.utf8))
    }

    private final class Capture {
        private let lock = NSLock()
        private var result: Result<QualificationMeasurements?, Error>?
        private var pingCount = 0

        func notePing() { lock.withLock { pingCount += 1 } }
        func pings() -> Int { lock.withLock { pingCount } }
        func store(_ value: Result<QualificationMeasurements?, Error>) { lock.withLock { result = value } }
        func read() -> Result<QualificationMeasurements?, Error>? { lock.withLock { result } }
    }
}

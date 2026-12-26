import Darwin
import Foundation

@main
struct QualificationServer {
    static func main() {
        do {
            try run()
        } catch {
            let category: String
            switch error {
            case InferenceError.invalidResponse: category = "MODEL_VALIDATION_FAILED"
            case InferenceError.processFailed: category = "MODEL_PROCESS_FAILED"
            case InferenceError.cancelled: category = "MODEL_CANCELLED"
            case InferenceError.recoveryRequired: category = "MODEL_RECOVERY_REQUIRED"
            default: category = FixtureWire.category(error)
            }
            print("phase23 stage=server result=\(category)")
            exit(1)
        }
    }

    static func run() throws {
        try FixtureWire.requireAccount(FixtureConfig.serverUID)
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--check-runner"] {
            try QualifiedRunner.verifyOnDisk()
            print("phase23 stage=on_disk_runner_pin result=PASS")
            return
        }

        guard args.count == 2, let pin = args.last, pin.utf8.count == 40,
              pin.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              pin != String(repeating: "0", count: 40) else { throw FixtureError.invalidInvocation }
        #if AEGIS_MODEL_FIXTURE
        guard args[0] == "--mock" || args[0] == "--mock-backend-failure" else { throw FixtureError.invalidInvocation }
        let injectFailure = args[0] == "--mock-backend-failure"
        #elseif AEGIS_QUALIFICATION_REAL
        guard args[0] == "--approved-real-inference" else { throw FixtureError.invalidInvocation }
        try ReviewJobActivation.require(socketName: "Phase23Containment", path: FixtureConfig.activation)
        try QualifiedRunner.verifyOnDisk()
        print("phase23 stage=containment_and_runner_pin result=PASS")
        let injectFailure = false
        #else
        #error("Choose exactly one qualification build mode.")
        #endif

        try withListener { listener in
            let wait = AuthenticatedTransport.deadline(seconds: 120)
            try AuthenticatedTransport.ready(listener, events: Int16(POLLIN), deadline: wait)
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { throw TransportError.socketFailure }
            defer { close(fd) }
            try AuthenticatedTransport.configure(fd)
            try AuthenticatedTransport.authenticate(fd, uid: FixtureConfig.clientUID, hash: pin)
            let (id, control) = try ChatProtocol.decodeRequest(AuthenticatedTransport.readFrame(fd))
            guard control == FixtureConfig.control else { throw TransportError.invalidFrame }
            print("phase23 stage=server_authenticated result=PASS")
            fflush(stdout)
            guard !injectFailure else {
                print("phase23 stage=mock_backend_failure result=INJECTED")
                throw FixtureError.unexpectedResult
            }

            let deadline = AuthenticatedTransport.deadline(seconds: 180)
            let measurements = try VerifiedLocalInference.qualify(until: deadline - 2_000_000_000)
            let output = try JSONEncoder().encode(measurements)
            try FixtureWire.answer(fd, text: String(decoding: output, as: UTF8.self), id: id, until: deadline)
            print("phase23 stage=confirmed_cleanup_and_response result=PASS")
        }
    }

    private static func withListener(_ body: (Int32) throws -> Void) throws {
        _ = try FixtureWire.inspect(FixtureConfig.stage, type: S_IFDIR, mode: 0o700, owner: FixtureConfig.serverUID)
        var existing = stat()
        guard lstat(FixtureConfig.socket, &existing) != 0, errno == ENOENT else { throw TransportError.unsafePath }
        let fd = try FixtureWire.openSocket()
        defer { close(fd) }
        var address = try AuthenticatedTransport.address(FixtureConfig.socket)
        let previousMask = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previousMask)
        guard bound == 0 else { throw TransportError.socketFailure }
        let original = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: FixtureConfig.serverUID)
        let result = Result {
            if FixtureConfig.crossAccount {
                guard try FixtureWire.invoke("/bin/chmod", arguments: [
                    "+a", "user:AEGISaegis allow write", FixtureConfig.socket,
                ]) == 0 else { throw FixtureError.accessPolicy }
            }
            let current = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: FixtureConfig.serverUID)
            guard FixtureWire.sameNode(original, current), listen(fd, 1) == 0 else { throw TransportError.unsafePath }
            print("phase23 stage=listen result=READY")
            fflush(stdout)
            try body(fd)
        }

        let current = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600, owner: FixtureConfig.serverUID)
        guard FixtureWire.sameNode(original, current), unlink(FixtureConfig.socket) == 0,
              lstat(FixtureConfig.socket, &existing) != 0, errno == ENOENT
        else { throw FixtureError.cleanupFailed }
        print("phase23 stage=ipc_socket_cleanup result=PASS")
        try result.get()
    }
}

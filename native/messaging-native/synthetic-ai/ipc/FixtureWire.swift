import Darwin
import Foundation

enum FixtureError: Error {
    case unexpectedResult, accessPolicy, cleanupFailed, invalidInvocation
}

enum FixtureWire {
    static let sample = "Cross-account synthetic question."
    static let pending = "Hold this synthetic reply for the concurrent control."
    static let parallel = "Second synthetic request."
    static let timeout = "Withhold the response for the deadline control."
    static let busy = Data("AEGIS-ERROR/1\nfixture-busy".utf8)
    static let malformed = Data("AEGIS-ERROR/1\nfixture-invalid-frame".utf8)
    static let timedOut = Data("AEGIS-ERROR/1\nfixture-timeout".utf8)
    static let operationLimit: UInt64 = 3

    static func log(_ stage: String, _ result: String = "PASS") {
        // All call sites use fixed strings or the allowlisted error category.
        print("phase22 stage=\(stage) result=\(result)")
        fflush(stdout)
    }

    static func category(_ error: Error) -> String {
        switch error {
        case TransportError.wrongAccount: return "WRONG_LOCAL_UID"
        case TransportError.wrongPeer: return "WRONG_PEER_UID"
        case PeerIdentityError.tokenUnavailable: return "AUDIT_TOKEN_UNAVAILABLE"
        case PeerIdentityError.codeUnavailable: return "GUEST_CODE_UNAVAILABLE"
        case PeerIdentityError.invalidHash: return "INVALID_PIN"
        case PeerIdentityError.invalidSignature: return "PINNED_IDENTITY_REFUSED"
        case TransportError.timeout: return "DEADLINE_EXCEEDED"
        case TransportError.unsafePath, FixtureError.accessPolicy: return "UNSAFE_ENDPOINT_OR_ACCESS"
        case TransportError.invalidFrame: return "INVALID_FRAME"
        case TransportError.socketFailure: return "SOCKET_IO_FAILED"
        case FixtureError.cleanupFailed: return "CLEANUP_FAILED"
        case FixtureError.invalidInvocation: return "INVALID_INVOCATION"
        default: return "UNEXPECTED_FIXTURE_RESULT"
        }
    }

    static func requireAccount(_ uid: uid_t) throws {
        guard getuid() == uid, geteuid() == uid else { throw TransportError.wrongAccount }
    }

    static func inspect(_ path: String, type: mode_t, mode: mode_t, owner: uid_t) throws -> stat {
        var result = stat()
        guard lstat(path, &result) == 0, result.st_uid == owner,
              result.st_mode & mode_t(S_IFMT) == type, result.st_mode & 0o7777 == mode
        else { throw TransportError.unsafePath }
        return result
    }

    static func sameNode(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    static func openSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TransportError.socketFailure }
        do {
            try AuthenticatedTransport.configure(fd)
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw TransportError.socketFailure }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static func connect(_ fd: Int32, until deadline: UInt64) throws {
        var address = try AuthenticatedTransport.address(FixtureConfig.socket)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        let failure = result == 0 ? 0 : errno
        try AuthenticatedTransport.completeConnect(fd, result: result, connectErrno: failure, until: deadline)
    }

    static func request(_ fd: Int32, text: String, until deadline: UInt64) throws -> String {
        let id = RequestCorrelation.newID()
        try AuthenticatedTransport.writeFrame(fd, data: ChatProtocol.encodeRequest(text, id: id), until: deadline)
        return id
    }

    static func answer(_ fd: Int32, text: String, id: String, until deadline: UInt64) throws {
        // The fixture echoes the request ID using the existing v2 codec.
        try AuthenticatedTransport.writeFrame(fd, data: ChatProtocol.encodeRequest(text, id: id), until: deadline)
    }

    static func read(_ fd: Int32, until deadline: UInt64) throws -> Data {
        try AuthenticatedTransport.readFrame(fd, timeoutSeconds: operationLimit, until: deadline)
    }

    static func negativeIdentityControls(_ fd: Int32, uid: uid_t, hash: String) throws {
        do {
            let incorrectUID: uid_t = uid == 501 ? 502 : 501
            try AuthenticatedTransport.authenticate(fd, uid: incorrectUID, hash: hash)
            throw FixtureError.unexpectedResult
        } catch TransportError.wrongPeer {
            log("wrong_uid_rejected")
        }
        do {
            try AuthenticatedTransport.authenticate(fd, uid: uid, hash: String(repeating: "0", count: 40))
            throw FixtureError.unexpectedResult
        } catch PeerIdentityError.invalidSignature {
            log("wrong_cdhash_rejected")
        }
    }

    static func invoke(_ executable: String, arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationReason == .exit ? process.terminationStatus : -1
    }
}

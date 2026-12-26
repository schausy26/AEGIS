import Darwin
import Foundation
import Security

// Disposable signed-process fixture for peer-auth-qualification.sh. It uses
// the production ServiceManagementPeer evaluation path over a temporary
// Unix-domain socket. It is not part of any installed application. It changes
// no permission, ACL, trust, keychain, LaunchAgent or live service state.

enum PeerAuthFixture {
    static func socketAddress(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8CString)
        guard !path.utf8.contains(0),
              bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() {
                buffer[index] = UInt8(bitPattern: byte)
            }
        }
        return address
    }

    static func bindSocket(_ path: String) -> Int32? {
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { return nil }
        guard var address = socketAddress(path) else { close(listener); return nil }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(listener, 8) == 0 else {
            close(listener)
            return nil
        }
        return listener
    }

    static func connectSocket(_ path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard var address = socketAddress(path) else { close(fd); return nil }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { close(fd); return nil }
        var enabled: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled,
                       socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func readToEnd(_ fd: Int32, timeoutSeconds: Int = 3) -> Data {
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv,
                   socklen_t(MemoryLayout<timeval>.size))
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                Darwin.recv(fd, $0.baseAddress, $0.count, 0)
            }
            if count <= 0 { break }
            output.append(contentsOf: buffer.prefix(count))
        }
        return output
    }

    static func describe(_ outcome: ServicePeerAuthOutcome) -> String {
        guard let denial = outcome.denial else { return "OK" }
        let stage = outcome.diagnostic?.stage ?? "none"
        let osStatus = outcome.diagnostic?.osStatus.map(String.init) ?? "none"
        let errnoValue = outcome.diagnostic?.errnoValue.map(String.init) ?? "none"
        return "DENIED denial=\(denial.rawValue) stage=\(stage) osstatus=\(osStatus) errno=\(errnoValue)"
    }

    static func verifyServer(socketPath: String, expectedPin: String) -> Int32 {
        guard let listener = bindSocket(socketPath) else {
            print("SERVER_ERROR=bind_failed")
            return 2
        }
        defer { close(listener) }
        print("FIXTURE_READY")
        fflush(stdout)
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return 2 }
        defer { close(fd) }
        let policy = ServiceManagementPolicy(allowedClientUID: geteuid(),
                                             approvedClientPins: [expectedPin])
        let outcome = ServiceManagementPeer.evaluate(socket: fd, policy: policy)
        print("RESULT=\(describe(outcome))")
        fflush(stdout)
        let response = outcome.denial == nil ? "OK\n" : "DENIED\n"
        _ = response.withCString { Darwin.send(fd, $0, strlen($0), 0) }
        _ = shutdown(fd, SHUT_WR)
        return 0
    }

    static func verifyClient(socketPath: String, expectedPin: String) -> Int32 {
        guard let fd = connectSocket(socketPath) else {
            print("CLIENT_ERROR=connect_failed")
            return 2
        }
        defer { close(fd) }
        let policy = ServiceManagementPolicy(allowedClientUID: geteuid(),
                                             approvedClientPins: [expectedPin])
        let outcome = ServiceManagementPeer.evaluate(socket: fd, policy: policy)
        print("CLIENT_RESULT=\(describe(outcome))")
        let response = String(decoding: readToEnd(fd), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        print("CLIENT_RESPONSE=\(response)")
        fflush(stdout)
        return 0
    }

    static func connectOnly(socketPath: String) -> Int32 {
        guard let fd = connectSocket(socketPath) else {
            print("CONTROL_ERROR=connect_failed")
            return 2
        }
        defer { close(fd) }
        let response = String(decoding: readToEnd(fd), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        print("CONTROL_RESPONSE=\(response)")
        fflush(stdout)
        return 0
    }

    static func listen(socketPath: String, connections: Int) -> Int32 {
        guard let listener = bindSocket(socketPath) else {
            print("LISTEN_ERROR=bind_failed")
            return 2
        }
        defer { close(listener) }
        print("FIXTURE_READY")
        fflush(stdout)
        for _ in 0..<connections {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { break }
            _ = readToEnd(fd, timeoutSeconds: 10)
            close(fd)
        }
        print("FIXTURE_DONE")
        fflush(stdout)
        return 0
    }
}

@main
struct PeerAuthFixtureMain {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        guard let mode = args.first else { exit(2) }
        switch mode {
        case "verify-server":
            guard args.count == 3 else { exit(2) }
            exit(PeerAuthFixture.verifyServer(socketPath: args[1], expectedPin: args[2]))
        case "verify-client":
            guard args.count == 3 else { exit(2) }
            exit(PeerAuthFixture.verifyClient(socketPath: args[1], expectedPin: args[2]))
        case "connect":
            guard args.count == 2 else { exit(2) }
            exit(PeerAuthFixture.connectOnly(socketPath: args[1]))
        case "listen":
            guard args.count == 3, let count = Int(args[2]), count > 0 else { exit(2) }
            exit(PeerAuthFixture.listen(socketPath: args[1], connections: count))
        default:
            exit(2)
        }
    }
}

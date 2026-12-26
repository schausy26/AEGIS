import Darwin
import Foundation

@main struct PeerIdentityTests {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("expected code hash") }
        var pair: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { fatalError("socketpair") }
        defer { close(pair[0]); close(pair[1]) }
        try PeerIdentity.verify(socket: pair[0], expectedHash: CommandLine.arguments[1])
        do { try PeerIdentity.verify(socket: pair[0], expectedHash: String(repeating: "0", count: 40)); fatalError("wrong identity accepted") }
        catch PeerIdentityError.invalidSignature {}
        do { try PeerIdentity.verify(socket: pair[0], expectedHash: "bad"); fatalError("invalid hash accepted") }
        catch PeerIdentityError.invalidHash {}
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aegis-peer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("socket").path
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { fatalError("socket") }
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { fatalError("socket path too long") }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = UInt8(bitPattern: byte) }
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(listener, 1) == 0 else { fatalError("listener") }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        child.arguments = ["-U", path]
        let input = Pipe(); child.standardInput = input
        try child.run()
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { fatalError("accept") }
        defer { close(connection); input.fileHandleForWriting.closeFile(); child.terminate(); child.waitUntilExit() }
        do { try PeerIdentity.verify(socket: connection, expectedHash: CommandLine.arguments[1]); fatalError("different executable accepted") }
        catch PeerIdentityError.invalidSignature {}
        print("Kernel audit-token identity checks passed")
    }
}

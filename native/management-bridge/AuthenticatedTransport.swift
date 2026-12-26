import Foundation
import Darwin

enum TransportError: Error {
    case wrongAccount
    case wrongPeer
    case socketFailure
    case timeout
    case invalidFrame
    case unsafePath
}

enum AuthenticatedTransport {
    static func deadline(seconds: UInt64) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds + seconds * 1_000_000_000
    }

    static let request = Data("AEGIS-AI/1\n".utf8)
    static let response = Data("AEGIS IPC READY\n".utf8)

    static func authenticate(
        _ fd: Int32,
        uid expected: uid_t,
        hash: String
    ) throws {
        var uid: uid_t = 0
        var gid: gid_t = 0

        guard expected != 0,
              getpeereid(fd, &uid, &gid) == 0,
              uid == expected
        else {
            throw TransportError.wrongPeer
        }

        try PeerIdentity.verify(
            socket: fd,
            expectedHash: hash
        )
    }

    static func configure(_ fd: Int32) throws {
        var enabled: Int32 = 1

        guard setsockopt(
            fd, SOL_SOCKET, SO_NOSIGPIPE,
            &enabled,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else {
            throw TransportError.socketFailure
        }

        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            throw TransportError.socketFailure
        }
    }

    /// A nonblocking connect can be pending; only a writable socket with
    /// SO_ERROR == 0 is connected. Peer authentication remains mandatory.
    static func completeConnect(
        _ fd: Int32, result: Int32, connectErrno: Int32,
        timeoutSeconds: UInt64 = 2, until: UInt64 = .max
    ) throws {
        if result == 0 { return }
        guard connectErrno == EINPROGRESS || connectErrno == EALREADY ||
              connectErrno == EWOULDBLOCK else {
            throw TransportError.socketFailure
        }
        try ready(fd, events: Int16(POLLOUT), deadline:
            min(until, deadline(seconds: timeoutSeconds)))
        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0,
              length == MemoryLayout<Int32>.size, socketError == 0 else {
            throw TransportError.socketFailure
        }
    }

    static func ready(
        _ fd: Int32,
        events: Int16,
        deadline: UInt64
    ) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds

            guard now < deadline else {
                throw TransportError.timeout
            }

            let remaining = deadline - now

            let milliseconds = Int32(
                min(remaining / 1_000_000 + 1, 1000)
            )

            var descriptor = pollfd(
                fd: fd,
                events: events,
                revents: 0
            )

            let result = Darwin.poll(
                &descriptor, 1, milliseconds
            )

            if result < 0 {
                if errno == EINTR { continue }
                throw TransportError.socketFailure
            }

            if result == 0 { continue }

            if descriptor.revents & events != 0 ||
               descriptor.revents & Int16(POLLHUP) != 0 {
                return
            }

            throw TransportError.socketFailure
        }
    }

    static func writeFrame(
        _ fd: Int32,
        data: Data, until: UInt64 = .max
    ) throws {
        guard !data.isEmpty, data.count <= 2048 else {
            throw TransportError.invalidFrame
        }

        let deadline = min(until, self.deadline(seconds: 2))

        var offset = 0

        while offset < data.count {
            try ready(
                fd,
                events: Int16(POLLOUT),
                deadline: deadline
            )

            let sent = data.withUnsafeBytes {
                Darwin.send(
                    fd,
                    $0.baseAddress!.advanced(by: offset),
                    data.count - offset,
                    MSG_DONTWAIT
                )
            }

            if sent < 0 &&
               (errno == EINTR || errno == EAGAIN ||
                errno == EWOULDBLOCK) {
                continue
            }

            guard sent > 0 else {
                throw TransportError.socketFailure
            }

            offset += sent
        }

        guard shutdown(fd, SHUT_WR) == 0 else {
            throw TransportError.socketFailure
        }
    }

    static func readFrame(
        _ fd: Int32,
        timeoutSeconds: UInt64 = 2, until: UInt64 = .max
    ) throws -> Data {
        let deadline = min(until, self.deadline(seconds: timeoutSeconds))

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 2049)

        while true {
            try ready(
                fd,
                events: Int16(POLLIN),
                deadline: deadline
            )

            let received = buffer.withUnsafeMutableBytes {
                Darwin.recv(
                    fd, $0.baseAddress,
                    $0.count, MSG_DONTWAIT
                )
            }

            if received < 0 &&
               (errno == EINTR || errno == EAGAIN ||
                errno == EWOULDBLOCK) {
                continue
            }

            guard received >= 0 else {
                throw TransportError.socketFailure
            }

            if received == 0 {
                return output
            }

            guard output.count + received <= 2048 else {
                throw TransportError.invalidFrame
            }

            output.append(
                contentsOf: buffer.prefix(received)
            )
        }
    }

    static func serve(
        _ fd: Int32,
        uid: uid_t,
        hash: String
    ) throws {
        try configure(fd)
        try authenticate(fd, uid: uid, hash: hash)

        let incoming = try readFrame(fd)

        guard incoming == request else {
            throw TransportError.invalidFrame
        }

        try writeFrame(fd, data: response)
    }

    static func address(
        _ path: String
    ) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8CString)

        guard !path.utf8.contains(0),
              bytes.count <= MemoryLayout.size(
                ofValue: address.sun_path
              )
        else {
            throw TransportError.unsafePath
        }

        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(
            MemoryLayout<sockaddr_un>.size
        )

        withUnsafeMutableBytes(
            of: &address.sun_path
        ) { buffer in
            for (index, byte) in bytes.enumerated() {
                buffer[index] = UInt8(bitPattern: byte)
            }
        }

        return address
    }
}

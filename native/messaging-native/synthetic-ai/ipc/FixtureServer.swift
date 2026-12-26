import Darwin
import Foundation

@main
struct FixtureServer {
    static func main() {
        do {
            try FixtureWire.requireAccount(FixtureConfig.serverUID)
            let args = Array(CommandLine.arguments.dropFirst())
            guard args.count == 1, let pin = args.first, pin.utf8.count == 40,
                  pin.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  pin != String(repeating: "0", count: 40) else { throw FixtureError.invalidInvocation }
            try serve(pin: pin)
            FixtureWire.log("server_suite")
        } catch {
            FixtureWire.log("server_failed", FixtureWire.category(error))
            exit(1)
        }
    }

    private static func serve(pin: String) throws {
        _ = try FixtureWire.inspect(FixtureConfig.stage, type: S_IFDIR, mode: 0o700, owner: FixtureConfig.serverUID)
        var prior = stat()
        guard lstat(FixtureConfig.socket, &prior) != 0, errno == ENOENT else { throw TransportError.unsafePath }

        umask(0o177)
        let listener = try FixtureWire.openSocket()
        defer { close(listener) }
        var address = try AuthenticatedTransport.address(FixtureConfig.socket)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw TransportError.socketFailure }
        // Save ownership and inode before changing permissions or accepting.
        let original = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600,
                                               owner: FixtureConfig.serverUID)
        let suite = Result {
            if FixtureConfig.crossAccount {
                guard try FixtureWire.invoke("/bin/chmod", arguments: [
                    "+a", "user:AEGISaegis allow write", FixtureConfig.socket,
                ]) == 0 else { throw FixtureError.accessPolicy }
            }
            let configured = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600,
                                                     owner: FixtureConfig.serverUID)
            guard FixtureWire.sameNode(original, configured) else { throw TransportError.unsafePath }
            guard listen(listener, 4) == 0 else { throw TransportError.socketFailure }
            let until = AuthenticatedTransport.deadline(seconds: 120)
            if FixtureConfig.crossAccount {
                try rejectWrongAccount(listener, pin: pin, until: until)
            }
            FixtureWire.log("server_socket_mode_0600")
            FixtureWire.log("listen", "READY")
            try exchangeSuite(listener, pin: pin, until: until)
        }

        let current = try FixtureWire.inspect(FixtureConfig.socket, type: S_IFSOCK, mode: 0o600,
                                              owner: FixtureConfig.serverUID)
        guard FixtureWire.sameNode(original, current), unlink(FixtureConfig.socket) == 0,
              lstat(FixtureConfig.socket, &prior) != 0, errno == ENOENT
        else { throw FixtureError.cleanupFailed }
        FixtureWire.log("socket_cleanup")
        try suite.get()
    }

    private static func accepted(_ listener: Int32, until: UInt64, _ use: (Int32) throws -> Void) throws {
        try AuthenticatedTransport.ready(listener, events: Int16(POLLIN), deadline: until)
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { throw TransportError.socketFailure }
        defer { close(fd) }
        try AuthenticatedTransport.configure(fd)
        try use(fd)
    }

    private static func authenticate(_ fd: Int32, pin: String) throws {
        try AuthenticatedTransport.authenticate(fd, uid: FixtureConfig.clientUID, hash: pin)
    }

    private static func rejectWrongAccount(_ listener: Int32, pin: String, until: UInt64) throws {
        let wrongUID = try FixtureWire.openSocket()
        defer { close(wrongUID) }
        try FixtureWire.connect(wrongUID, until: until)
        try accepted(listener, until: until) { fd in
            do {
                try authenticate(fd, pin: pin)
                throw FixtureError.unexpectedResult
            } catch TransportError.wrongPeer {
                FixtureWire.log("server_actual_wrong_uid_rejected")
            }
        }
    }

    private static func exchangeSuite(_ listener: Int32, pin: String, until: UInt64) throws {
        // The separate same-UID executable connects and waits for rejection.
        try accepted(listener, until: until) { fd in
            do {
                try authenticate(fd, pin: pin)
                throw FixtureError.unexpectedResult
            } catch PeerIdentityError.invalidSignature {
                FixtureWire.log("server_unpinned_peer_rejected")
            }
        }
        try accepted(listener, until: until) { fd in
            try authenticate(fd, pin: pin)
            FixtureWire.log("server_authenticated")
            try FixtureWire.negativeIdentityControls(fd, uid: FixtureConfig.clientUID, hash: pin)
            let (id, prompt) = try ChatProtocol.decodeRequest(FixtureWire.read(fd, until: until))
            guard prompt == FixtureWire.sample else { throw FixtureError.unexpectedResult }
            try sendMock(fd, id: id, prompt: prompt, until: until)
            FixtureWire.log("server_authenticated_exchange")
        }
        try accepted(listener, until: until) { fd in
            try authenticate(fd, pin: pin)
            let frame = try FixtureWire.read(fd, until: until)
            do {
                _ = try ChatProtocol.decodeRequest(frame)
                throw FixtureError.unexpectedResult
            } catch TransportError.invalidFrame {
                try AuthenticatedTransport.writeFrame(fd, data: FixtureWire.malformed, until: until)
                FixtureWire.log("server_malformed_rejected")
            }
        }
        try accepted(listener, until: until) { fd in
            try authenticate(fd, pin: pin)
            let readDeadline = min(until, (DispatchTime.now() + .milliseconds(500)).uptimeNanoseconds)
            do {
                _ = try FixtureWire.read(fd, until: readDeadline)
                throw FixtureError.unexpectedResult
            } catch TransportError.timeout {
                try AuthenticatedTransport.writeFrame(fd, data: FixtureWire.timedOut, until: until)
                FixtureWire.log("server_input_timeout")
            }
        }
        try accepted(listener, until: until) { fd in
            try authenticate(fd, pin: pin)
            guard try FixtureWire.read(fd, until: until).isEmpty else { throw FixtureError.unexpectedResult }
            FixtureWire.log("server_client_disconnected")
        }
        try accepted(listener, until: until) { fd in
            try authenticate(fd, pin: pin)
            let (_, prompt) = try ChatProtocol.decodeRequest(FixtureWire.read(fd, until: until))
            guard prompt == FixtureWire.timeout else { throw FixtureError.unexpectedResult }
            // Deliberately keep the response side open beyond the client budget.
            usleep(500_000)
            FixtureWire.log("server_response_withheld")
        }
        try accepted(listener, until: until) { primary in
            try authenticate(primary, pin: pin)
            let window = min(until, AuthenticatedTransport.deadline(seconds: FixtureWire.operationLimit))
            let (id, prompt) = try ChatProtocol.decodeRequest(FixtureWire.read(primary, until: window))
            guard prompt == FixtureWire.pending else { throw FixtureError.unexpectedResult }
            // Hold the first accepted request while servicing the second
            // socket. Only the first reaches the deterministic responder.
            try accepted(listener, until: window) { secondary in
                try authenticate(secondary, pin: pin)
                let (otherID, otherPrompt) = try ChatProtocol.decodeRequest(FixtureWire.read(secondary, until: window))
                guard otherID != id, otherPrompt == FixtureWire.parallel else { throw FixtureError.unexpectedResult }
                try AuthenticatedTransport.writeFrame(secondary, data: FixtureWire.busy, until: window)
                FixtureWire.log("server_parallel_request_rejected")
            }
            try sendMock(primary, id: id, prompt: prompt, until: window)
            FixtureWire.log("server_primary_completed")
        }
        for _ in 0..<2 {
            try accepted(listener, until: until) { fd in
                try authenticate(fd, pin: pin)
                let request = try ContextWire.request(FixtureWire.read(fd, until: until))
                let started = DispatchTime.now()
                guard started < request.budget.startupDeadline(from: started) else { throw TransportError.timeout }
                let reply = SyntheticMessagingRoute.mockReply(request.prompt, history: request.history)
                guard DispatchTime.now() < request.budget.generationDeadline(from: started),
                      DispatchTime.now() < request.budget.cleanupDeadline else { throw TransportError.timeout }
                // The deterministic mock owns no model process or persistent context.
                let response = ContextWire.Reply(id: request.id, answer: reply, cleanupConfirmed: true)
                try AuthenticatedTransport.writeFrame(fd, data: ContextWire.encode(response),
                    until: min(until, request.budget.backendDeadline.uptimeNanoseconds))
            }
        }
        FixtureWire.log("server_authenticated_context")
    }

    private static func sendMock(_ fd: Int32, id: String, prompt: String, until deadline: UInt64) throws {
        let reply = SyntheticMessagingRoute.mockReply(prompt)
        try FixtureWire.answer(fd, text: reply, id: id, until: deadline)
    }
}

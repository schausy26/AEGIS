import Darwin
import Foundation

enum BridgeAgentError: Error {
    case wrongRole
    case wrongLocalAccount
    case invalidSignature
    case invalidConfiguration
    case socketUnsafe
    case socketIO
    case stateUnavailable
    case alreadyRunning

    var category: BridgeCategory {
        switch self {
        case .wrongRole, .wrongLocalAccount, .invalidConfiguration: return .wrongAccount
        case .invalidSignature: return .signatureInvalid
        case .socketUnsafe, .socketIO: return .unavailable
        case .stateUnavailable: return .stateUnavailable
        case .alreadyRunning: return .overloaded
        }
    }

    var explanation: String {
        switch self {
        case .wrongRole:
            return "The bridge agent must run in the AEGISaegis account."
        case .wrongLocalAccount:
            return "The operating-system identity does not match the approved AEGISaegis account."
        case .invalidSignature:
            return "This build's code signature does not match the expected pin. Startup refused."
        case .invalidConfiguration:
            return "The bridge socket or account configuration is not valid."
        case .socketUnsafe:
            return "The private socket directory or socket path failed ownership and permission checks."
        case .socketIO:
            return "The agent could not bind or listen on its private Unix socket."
        case .stateUnavailable:
            return "The private state directory or replay ledger is unavailable. Check ownership and permissions."
        case .alreadyRunning:
            return "Another bridge agent holds the private state lock."
        }
    }
}

final class BridgeHealthState {
    private let lock = NSLock()
    private var active = false

    func setActive(_ value: Bool) {
        lock.lock()
        active = value
        lock.unlock()
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }
}

enum BridgeSocketError: Error {
    case invalidPath(path: String)
    case staleSocketUnsafe(path: String, reason: String)
    case unlinkFailed(path: String, errno: Int32)
    case socketCreateFailed(errno: Int32)
    case configureFailed(reason: String)
    case bindFailed(path: String, errno: Int32)
    case chmodFailed(path: String, errno: Int32)
    case aclFailed(path: String, action: String, errno: Int32)
    case socketUnsafe(path: String, reason: String)
    case listenFailed(errno: Int32)

    var explanation: String {
        switch self {
        case .invalidPath(let path):
            return "The configured socket path is not valid: \(path)."
        case .staleSocketUnsafe(let path, let reason):
            return "The existing path at \(path) is not a safe stale socket: \(reason)"
        case .unlinkFailed(let path, let code):
            return "Could not remove the stale socket at \(path): \(bridgePOSIXReason(code))."
        case .socketCreateFailed(let code):
            return "Could not create the Unix socket: \(bridgePOSIXReason(code))."
        case .configureFailed(let reason):
            return "Could not configure the Unix socket: \(reason)"
        case .bindFailed(let path, let code):
            return "Could not bind the Unix socket at \(path): \(bridgePOSIXReason(code))."
        case .chmodFailed(let path, let code):
            return "Could not set mode 0600 on the socket at \(path): \(bridgePOSIXReason(code))."
        case .aclFailed(let path, let action, let code):
            return "Could not \(action) for the socket directory or socket at \(path): \(bridgePOSIXReason(code))."
        case .socketUnsafe(let path, let reason):
            return "The socket at \(path) failed a safety check: \(reason)"
        case .listenFailed(let code):
            return "Could not listen on the Unix socket: \(bridgePOSIXReason(code))."
        }
    }
}

struct BoundBridgeSocket {
    let fd: Int32
    let identity: BridgeFileIdentity
}

enum BridgeSocketSupport {
    static func bind(socketPath: String, viewer: AccountIdentity?) throws -> BoundBridgeSocket {
        guard socketPath.hasPrefix("/"), !socketPath.contains("\0") else {
            throw BridgeSocketError.invalidPath(path: socketPath)
        }
        let directoryPath = (socketPath as NSString).deletingLastPathComponent
        guard !directoryPath.isEmpty, directoryPath != "/" else {
            throw BridgeSocketError.invalidPath(path: socketPath)
        }
        let owner = geteuid()
        try BridgePrivateDirectory.ensure(directoryPath, role: "socket directory")
        if let viewer, viewer.uid != owner {
            errno = 0
            guard bridge_allow_directory_search(directoryPath, viewer.uid) == 0 else {
                let code = errno == 0 ? EACCES : errno
                throw BridgeSocketError.aclFailed(
                    path: directoryPath,
                    action: "add manager search permission",
                    errno: code
                )
            }
        }

        var existing = stat()
        if lstat(socketPath, &existing) == 0 {
            let type = existing.st_mode & mode_t(S_IFMT)
            if type == mode_t(S_IFLNK) {
                throw BridgeSocketError.staleSocketUnsafe(
                    path: socketPath,
                    reason: "It is a symbolic link, not a socket."
                )
            }
            if type != mode_t(S_IFSOCK) {
                throw BridgeSocketError.staleSocketUnsafe(path: socketPath, reason: "It is not a socket.")
            }
            if existing.st_uid != owner {
                throw BridgeSocketError.staleSocketUnsafe(
                    path: socketPath,
                    reason: "It is owned by UID \(existing.st_uid), not UID \(owner)."
                )
            }
            if (existing.st_mode & 0o7777) != 0o600 {
                throw BridgeSocketError.staleSocketUnsafe(
                    path: socketPath,
                    reason: "It has mode \(bridgeModeString(existing.st_mode)), but mode 0600 is required."
                )
            }
            guard unlink(socketPath) == 0 else {
                throw BridgeSocketError.unlinkFailed(path: socketPath, errno: errno)
            }
        } else {
            let inspectCode = errno
            guard inspectCode == ENOENT else {
                throw BridgeSocketError.socketUnsafe(
                    path: socketPath,
                    reason: "Could not inspect the path: \(bridgePOSIXReason(inspectCode))."
                )
            }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeSocketError.socketCreateFailed(errno: errno) }
        var keepFD = false
        defer {
            if !keepFD {
                close(fd)
                unlinkOwnedSocketIfPresent(socketPath: socketPath, owner: owner)
            }
        }
        do {
            try AuthenticatedTransport.configure(fd)
        } catch {
            throw BridgeSocketError.configureFailed(reason: "Transport configuration failed.")
        }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw BridgeSocketError.configureFailed(
                reason: "Could not make the socket non-blocking: \(bridgePOSIXReason(errno))."
            )
        }
        var address: sockaddr_un
        do {
            address = try AuthenticatedTransport.address(socketPath)
        } catch {
            throw BridgeSocketError.invalidPath(path: socketPath)
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw BridgeSocketError.bindFailed(path: socketPath, errno: errno) }
        guard chmod(socketPath, 0o600) == 0 else {
            throw BridgeSocketError.chmodFailed(path: socketPath, errno: errno)
        }
        guard let identity = inspectSocket(socketPath, owner: owner) else {
            throw BridgeSocketError.socketUnsafe(
                path: socketPath,
                reason: "Owner, type or mode check failed after bind."
            )
        }
        if let viewer, viewer.uid != owner {
            errno = 0
            guard bridge_allow_socket_write(socketPath, viewer.uid) == 0 else {
                let code = errno == 0 ? EACCES : errno
                throw BridgeSocketError.aclFailed(
                    path: socketPath,
                    action: "add manager write permission",
                    errno: code
                )
            }
            guard let after = inspectSocket(socketPath, owner: owner),
                  after == identity else {
                throw BridgeSocketError.socketUnsafe(
                    path: socketPath,
                    reason: "The socket changed after its ACL was set."
                )
            }
        }
        guard listen(fd, 8) == 0 else { throw BridgeSocketError.listenFailed(errno: errno) }
        guard let confirmed = inspectSocket(socketPath, owner: owner),
              confirmed == identity else {
            throw BridgeSocketError.socketUnsafe(
                path: socketPath,
                reason: "The socket changed before listen completed."
            )
        }
        keepFD = true
        return BoundBridgeSocket(fd: fd, identity: identity)
    }

    static func inspectSocket(_ path: String, owner: uid_t) -> BridgeFileIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_uid == owner,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK),
              (info.st_mode & 0o7777) == 0o600 else { return nil }
        return BridgeFileIdentity(info)
    }

    static func unlinkIfOwned(socketPath: String, identity: BridgeFileIdentity) {
        var info = stat()
        guard lstat(socketPath, &info) == 0,
              BridgeFileIdentity(info) == identity,
              info.st_uid == geteuid(),
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK),
              (info.st_mode & 0o7777) == 0o600 else { return }
        _ = unlink(socketPath)
    }

    private static func unlinkOwnedSocketIfPresent(socketPath: String, owner: uid_t) {
        var info = stat()
        guard lstat(socketPath, &info) == 0,
              info.st_uid == owner,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK),
              (info.st_mode & 0o7777) == 0o600 else { return }
        _ = unlink(socketPath)
    }
}

struct AgentSnapshot {
    let running: Bool
    let listening: Bool
    let accountUID: uid_t
    let accountName: String
    let pin: String
    let uptimeSeconds: Int
    let authenticatedConnections: Int
    let completedRequests: Int
    let rejectedConnections: Int
    let replayRefusals: Int
    let malformedRequests: Int
    let lastCategory: BridgeCategory?
    let lastRequestAt: Date?
    let admissionCount: Int?
    let stateHealthy: Bool
}

final class BridgeAgentServer {
    let configuration: BridgeConfiguration
    let stateStore: BridgeStateStore
    let services: ServiceControlling
    let presence: PresenceProviding
    let health: BridgeHealthState
    let diagnostics: BridgeDiagnostics

    private let acceptQueue = DispatchQueue(label: "com.aegis.management-bridge.agent.accept")
    private let workerQueue = DispatchQueue(
        label: "com.aegis.management-bridge.agent.worker",
        attributes: .concurrent
    )
    private let workers: DispatchSemaphore
    private let lock = NSLock()
    private let stopSemaphore = DispatchSemaphore(value: 0)

    private var listenerFD: Int32 = -1
    private var socketIdentity: BridgeFileIdentity?
    private var running = false
    private var stopRequested = false
    private var startedAt = DispatchTime.now()

    private var authenticatedConnections = 0
    private var completedRequests = 0
    private var rejectedConnections = 0
    private var replayRefusals = 0
    private var malformedRequests = 0
    private var lastCategory: BridgeCategory?
    private var lastRequestAt: Date?

    init(
        configuration: BridgeConfiguration,
        services: ServiceControlling,
        presence: PresenceProviding
    ) throws {
        guard configuration.role == .agent else { throw BridgeAgentError.wrongRole }
        guard let stateDirectory = configuration.stateDirectory,
              !stateDirectory.isEmpty else { throw BridgeAgentError.invalidConfiguration }
        guard configuration.socketPath.hasPrefix("/"),
              !configuration.socketPath.contains("\0") else {
            throw BridgeAgentError.invalidConfiguration
        }
        guard BridgeAccountPolicy.currentMatches(configuration.localIdentity) else {
            throw BridgeAgentError.wrongLocalAccount
        }
        guard BridgeAccountPolicy.accountName(for: configuration.peerIdentity.uid) ==
            configuration.peerIdentity.accountName else {
            throw BridgeAgentError.invalidConfiguration
        }
        guard CodeSignatureIdentity.validPin(configuration.peerPin),
              (try? CodeSignatureIdentity.verifySelf(expectedHash: configuration.peerPin)) != nil else {
            throw BridgeAgentError.invalidSignature
        }

        let store = try BridgeStateStore(
            directoryPath: stateDirectory,
            retentionMs: configuration.ledgerRetentionMs
        )
        let health = BridgeHealthState()
        self.configuration = configuration
        self.stateStore = store
        self.services = services
        self.presence = presence
        self.health = health
        self.workers = DispatchSemaphore(value: configuration.serverMaxWorkers)
        self.diagnostics = BridgeDiagnostics(
            configuration: configuration,
            stateStore: store,
            services: services,
            presence: presence,
            socketIsActive: { [health] in health.isActive }
        )
    }

    deinit {
        if listenerFD >= 0 {
            close(listenerFD)
        }
    }

    func start() throws {
        lock.lock()
        guard !running, listenerFD < 0 else {
            lock.unlock()
            throw BridgeAgentError.alreadyRunning
        }
        lock.unlock()

        let viewer: AccountIdentity? = configuration.localIdentity == BridgeAccountPolicy.agent
            ? configuration.peerIdentity : nil
        let bound = try BridgeSocketSupport.bind(socketPath: configuration.socketPath, viewer: viewer)

        lock.lock()
        guard listenerFD < 0, !running else {
            lock.unlock()
            close(bound.fd)
            BridgeSocketSupport.unlinkIfOwned(
                socketPath: configuration.socketPath,
                identity: bound.identity
            )
            throw BridgeAgentError.alreadyRunning
        }
        listenerFD = bound.fd
        socketIdentity = bound.identity
        running = true
        stopRequested = false
        startedAt = DispatchTime.now()
        health.setActive(true)
        lock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(fd: bound.fd, identity: bound.identity)
        }
    }

    func stop() {
        lock.lock()
        let wasRunning = running || listenerFD >= 0
        if wasRunning { stopRequested = true }
        lock.unlock()
        guard wasRunning else { return }
        _ = stopSemaphore.wait(timeout: .now() + .seconds(2))
        health.setActive(false)
        stateStore.close()
    }

    func snapshot() -> AgentSnapshot {
        lock.lock()
        let runningSnapshot = running
        let start = startedAt
        let authenticated = authenticatedConnections
        let completed = completedRequests
        let rejected = rejectedConnections
        let replays = replayRefusals
        let malformed = malformedRequests
        let category = lastCategory
        let lastDate = lastRequestAt
        lock.unlock()
        let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        return AgentSnapshot(
            running: runningSnapshot,
            listening: health.isActive,
            accountUID: configuration.localIdentity.uid,
            accountName: configuration.localIdentity.accountName,
            pin: configuration.peerPin,
            uptimeSeconds: max(0, Int(elapsed / 1_000_000_000)),
            authenticatedConnections: authenticated,
            completedRequests: completed,
            rejectedConnections: rejected,
            replayRefusals: replays,
            malformedRequests: malformed,
            lastCategory: category,
            lastRequestAt: lastDate,
            admissionCount: stateStore.admissionCount(),
            stateHealthy: stateStore.healthCheck()
        )
    }

    private func acceptLoop(fd: Int32, identity: BridgeFileIdentity) {
        defer {
            close(fd)
            BridgeSocketSupport.unlinkIfOwned(socketPath: configuration.socketPath, identity: identity)
            health.setActive(false)
            lock.lock()
            listenerFD = -1
            socketIdentity = nil
            running = false
            lock.unlock()
            stopSemaphore.signal()
        }

        while true {
            lock.lock()
            let shouldStop = stopRequested
            lock.unlock()
            if shouldStop { break }

            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&descriptor, 1, 100)
            if result < 0 {
                if errno == EINTR { continue }
                break
            }
            if result == 0 { continue }
            if descriptor.revents & Int16(POLLIN) != 0 {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                guard workers.wait(timeout: .now()) == .success else {
                    close(client)
                    recordRejected(.overloaded)
                    continue
                }
                workerQueue.async { [weak self] in
                    defer { self?.workers.signal() }
                    self?.handleConnection(client)
                }
            } else if descriptor.revents & Int16(POLLERR | POLLNVAL) != 0 {
                break
            }
        }
    }

    private func handleConnection(_ fd: Int32) {
        defer { close(fd) }

        do {
            try AuthenticatedTransport.configure(fd)
            try AuthenticatedTransport.authenticate(
                fd,
                uid: configuration.peerIdentity.uid,
                hash: configuration.peerPin
            )
            guard let accountName = BridgeAccountPolicy.accountName(for: configuration.peerIdentity.uid),
                  accountName == configuration.peerIdentity.accountName else {
                recordRejected(.wrongAccount)
                return
            }
            lock.lock()
            authenticatedConnections += 1
            lock.unlock()
        } catch {
            recordRejected(categoryForConnectionError(error))
            return
        }

        let timeoutMs = configuration.serverReadTimeoutMs
        let deadlineNanoseconds = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        let frame: Data
        do {
            frame = try AuthenticatedTransport.readFrame(
                fd,
                timeoutSeconds: UInt64(max(1, (timeoutMs + 999) / 1_000)),
                until: deadlineNanoseconds
            )
        } catch TransportError.invalidFrame {
            send(.failure(requestID: BridgeProtocol.unknownRequestID, code: .invalidRequest), to: fd)
            return
        } catch TransportError.timeout {
            recordIncomplete(.deadlineExceeded)
            return
        } catch {
            recordIncomplete(.connectionClosed)
            return
        }

        let request: BridgeRequest
        do {
            request = try BridgeRequest.decode(frame)
        } catch {
            send(.failure(requestID: BridgeProtocol.unknownRequestID, code: .invalidRequest), to: fd)
            return
        }

        let now = BridgeProtocol.nowMs()
        guard request.isFresh(
            nowMs: now,
            maxAgeMs: configuration.requestMaxAgeMs,
            futureSkewMs: configuration.futureSkewMs
        ) else {
            send(.failure(requestID: request.requestID, code: .expiredRequest), to: fd)
            return
        }

        do {
            let admitted = try stateStore.admit(
                request,
                nowMs: now,
                retentionMs: configuration.ledgerRetentionMs
            )
            guard admitted else {
                send(.failure(requestID: request.requestID, code: .replayRefused), to: fd)
                return
            }
        } catch {
            send(.failure(requestID: request.requestID, code: .stateUnavailable), to: fd)
            return
        }

        let response = diagnostics.execute(request, peerVerified: true)
        send(response, to: fd)
    }

    private func send(_ response: BridgeResponse, to fd: Int32) {
        do {
            let data = try response.encode()
            try AuthenticatedTransport.writeFrame(
                fd,
                data: data,
                until: AuthenticatedTransport.deadline(
                    seconds: UInt64(max(1, (configuration.responseTimeoutMs + 999) / 1_000))
                )
            )
            recordCompleted(response.code)
        } catch {
            recordCompleted(response.code == .ok ? .connectionClosed : response.code)
        }
    }

    private func categoryForConnectionError(_ error: Error) -> BridgeCategory {
        if let transport = error as? TransportError {
            switch transport {
            case .wrongPeer: return .wrongAccount
            case .timeout: return .deadlineExceeded
            default: return .authenticationFailed
            }
        }
        if error is PeerIdentityError { return .authenticationFailed }
        return .authenticationFailed
    }

    private func recordRejected(_ category: BridgeCategory) {
        lock.lock()
        rejectedConnections += 1
        lastCategory = category
        lastRequestAt = Date()
        lock.unlock()
    }

    private func recordIncomplete(_ category: BridgeCategory) {
        lock.lock()
        lastCategory = category
        lastRequestAt = Date()
        lock.unlock()
    }

    private func recordCompleted(_ category: BridgeCategory) {
        lock.lock()
        completedRequests += 1
        if category == .replayRefused { replayRefusals += 1 }
        if category == .invalidRequest { malformedRequests += 1 }
        lastCategory = category
        lastRequestAt = Date()
        lock.unlock()
    }
}

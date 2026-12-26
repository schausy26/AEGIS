import CryptoKit
import Darwin
import Foundation
import Security

// Phase 5.2 authenticated, least-privilege management interface for the AEGIS
// desktop command center. The protocol is read-only: only fixed status queries
// are accepted. A peer must come from the approved UID and match an exact
// pinned CDHash. The default policy approves no client pin, so every peer is
// denied until a separately reviewed command-center binary pin is added.

enum ServiceManagementCommand: String, CaseIterable {
    case status
    case health
    case capabilities
}

enum ServiceManagementDenial: String, Error, Equatable {
    case wrongAccount = "wrong_account"
    case unauthorizedPeer = "unauthorized_peer"
    case unconfigured = "unconfigured"
    case malformedRequest = "malformed_request"
    case tooLarge = "too_large"
    case unknownCommand = "unknown_command"
}

// Phase 5.3 cross-account socket boundary. The socket directory stays owned by
// the service account and mode 0700. The proposed ACL grants UID 501 search on
// that directory and write on the socket only; no home directory or private
// support directory is exposed. Applying these ACLs and approving a client
// CDHash pin both require supervised operator approval.
@_silgen_name("service_allow_directory_search")
private func serviceAllowDirectorySearch(_ path: UnsafePointer<CChar>?, _ viewer: uid_t) -> Int32
@_silgen_name("service_allow_socket_write")
private func serviceAllowSocketWrite(_ path: UnsafePointer<CChar>?, _ viewer: uid_t) -> Int32

enum ServiceManagementBoundary {
    static let managerUID: uid_t = 501
    static let managerAccount = "exampleuser"
    static let directoryMode: mode_t = 0o700
    static let socketMode: mode_t = 0o600
    static let directoryACL = "user:exampleuser allow search"
    static let socketACL = "user:exampleuser allow write"

    enum BoundaryError: Error, Equatable {
        case unsafeDirectory
        case directoryUnavailable
    }

    static func validateDirectory(_ path: String, owner: uid_t) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 &&
            info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) &&
            info.st_uid == owner &&
            info.st_mode & 0o7777 == directoryMode
    }

    static func validateSocket(_ path: String, owner: uid_t) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 &&
            info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) &&
            info.st_uid == owner &&
            info.st_mode & 0o7777 == socketMode &&
            info.st_mode & 0o022 == 0
    }

    /// Remove a stale socket only when the path is a socket owned by the
    /// service account with exact owner-only mode. Any other object is refused
    /// and left untouched.
    static func prepareSocketPath(_ path: String,
                                  owner: uid_t = geteuid()) -> Bool {
        var info = stat()
        if lstat(path, &info) != 0 {
            return errno == ENOENT
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
              info.st_uid == owner,
              info.st_mode & 0o7777 == socketMode else {
            return false
        }
        return unlink(path) == 0
    }

    /// Apply the exact single-entry ACLs after the service binds its socket.
    /// This changes only the dedicated directory and socket, never the home
    /// or support directory. It must run only under supervised deployment.
    static func applyManagerAccess(directory: String, socket: String,
                                   viewerUID: uid_t = managerUID) -> Bool {
        guard viewerUID != 0,
              validateDirectory(directory, owner: geteuid()) else {
            return false
        }
        return serviceAllowDirectorySearch(directory, viewerUID) == 0 &&
            serviceAllowSocketWrite(socket, viewerUID) == 0
    }

    /// Create or validate the dedicated socket directory. An existing path
    /// with a different owner, type or mode is refused, never repaired.
    @discardableResult
    static func ensureSocketDirectory(_ path: String,
                                      owner: uid_t = geteuid()) throws -> String {
        if validateDirectory(path, owner: owner) { return path }
        var info = stat()
        if lstat(path, &info) == 0 {
            throw BoundaryError.unsafeDirectory
        }
        guard errno == ENOENT else { throw BoundaryError.unsafeDirectory }
        guard mkdir(path, directoryMode) == 0 || errno == EEXIST else {
            throw BoundaryError.directoryUnavailable
        }
        guard validateDirectory(path, owner: owner) else {
            throw BoundaryError.unsafeDirectory
        }
        return path
    }
}

// MARK: Signed external client-pin configuration

// The service approves a Command Center by exact executable CDHash. Embedding
// that pin list in the service binary would create a circular dependency: the
// service CDHash changes when the pin changes, and the Command Center embeds
// the service CDHash. The pin list therefore lives in a private UID 502 file,
// authenticated by an Ed25519 signature whose public key is pinned in the
// service build. Missing, unreadable, malformed or badly signed configuration
// falls back to the empty deny-all policy.

enum ServicePinPolicyLoad: Equatable {
    case policy(ServiceManagementPolicy, generation: Int)
    case absent
    case invalid
}

struct ServicePinGenerationGuard: Equatable {
    private(set) var highest: Int?

    init(highest: Int? = nil) {
        self.highest = highest
    }

    /// Accept the current or a newer manifest generation. A lower generation
    /// is treated as a rollback attempt until the service is restarted.
    mutating func accept(_ generation: Int) -> Bool {
        guard generation > 0 else { return false }
        if let highest, generation < highest { return false }
        highest = generation
        return true
    }
}

struct ServicePinPolicyEvaluation {
    let policy: ServiceManagementPolicy
    let reason: String?
}

final class ServicePinPolicyEvaluator {
    private let lock = NSLock()
    private var guardState = ServicePinGenerationGuard()

    func evaluate(manifestPath: String = ServicePaths.approvedClientsPath,
                  publicKeyBase64: String) -> ServicePinPolicyEvaluation {
        let loaded = ServiceManagementPinConfiguration.load(
            manifestPath: manifestPath, publicKeyBase64: publicKeyBase64)
        lock.lock()
        defer { lock.unlock() }
        switch loaded {
        case .policy(let policy, let generation):
            guard guardState.accept(generation) else {
                return ServicePinPolicyEvaluation(policy: .standard,
                                                  reason: "pin_generation_rollback")
            }
            return ServicePinPolicyEvaluation(policy: policy, reason: nil)
        case .absent:
            return ServicePinPolicyEvaluation(policy: .standard, reason: nil)
        case .invalid:
            return ServicePinPolicyEvaluation(policy: .standard,
                                              reason: "pin_configuration_invalid")
        }
    }
}

enum ServiceManagementPinConfiguration {
    static let version = 1
    static let maxBytes = 4_096
    static let maxPins = 8
    static let requiredKeys: Set<String> = [
        "version", "allowedClientUID", "generation", "approvedClientPins", "signature",
    ]

    static func canonicalPayload(allowedClientUID: uid_t, generation: Int,
                                 pins: [String]) -> String {
        "aegis-client-pin-manifest-v1\n" +
            "allowedClientUID=\(allowedClientUID)\n" +
            "generation=\(generation)\n" +
            "approvedClientPins=\(pins.joined(separator: ","))\n"
    }

    static func decodePublicKey(_ base64: String) -> Curve25519.Signing.PublicKey? {
        guard let data = Data(base64Encoded: base64), data.count == 32 else {
            return nil
        }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: data)
    }

    static func verifyManifest(_ data: Data,
                               publicKeyBase64: String) -> ServicePinPolicyLoad {
        guard data.count > 0, data.count <= maxBytes,
              let publicKey = decodePublicKey(publicKeyBase64),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let object = parsed as? [String: Any],
              Set(object.keys) == requiredKeys,
              object["version"] as? Int == version,
              let allowedUID = object["allowedClientUID"] as? Int,
              allowedUID == Int(ServiceManagementBoundary.managerUID),
              let generation = object["generation"] as? Int,
              (1...1_000_000_000).contains(generation),
              let rawPins = object["approvedClientPins"] as? [String],
              (1...maxPins).contains(rawPins.count),
              rawPins.allSatisfy(ServiceManagementPolicy.validPin),
              rawPins == rawPins.sorted(),
              Set(rawPins).count == rawPins.count,
              let signatureText = object["signature"] as? String,
              let signature = Data(base64Encoded: signatureText),
              signature.count == 64 else {
            return .invalid
        }
        let payload = Data(canonicalPayload(allowedClientUID: uid_t(allowedUID),
            generation: generation, pins: rawPins).utf8)
        guard publicKey.isValidSignature(signature, for: payload) else {
            return .invalid
        }
        return .policy(ServiceManagementPolicy(allowedClientUID: uid_t(allowedUID),
            approvedClientPins: rawPins), generation: generation)
    }

    static func load(manifestPath: String, publicKeyBase64: String,
                     expectedOwner: uid_t = geteuid()) -> ServicePinPolicyLoad {
        let directory = URL(fileURLWithPath: manifestPath)
            .deletingLastPathComponent().path
        guard (try? ServiceHealthStore.requirePrivateDirectory(directory,
            owner: expectedOwner)) != nil else {
            return .invalid
        }
        let fd = open(manifestPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            return errno == ENOENT ? .absent : .invalid
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == expectedOwner,
              info.st_nlink == 1,
              info.st_mode & 0o7777 == 0o600,
              info.st_size > 0,
              info.st_size <= maxBytes else {
            return .invalid
        }
        var data = Data(count: Int(info.st_size))
        let total = data.count
        var offset = 0
        while offset < total {
            let count = data.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), total - offset)
            }
            if count <= 0 { return .invalid }
            offset += count
        }
        var extra = [UInt8](repeating: 0, count: 1)
        if Darwin.read(fd, &extra, 1) > 0 { return .invalid }
        return verifyManifest(data, publicKeyBase64: publicKeyBase64)
    }
}

struct ServiceManagementPolicy: Equatable {
    let allowedClientUID: uid_t
    let approvedClientPins: [String]

    static let standard = ServiceManagementPolicy(allowedClientUID: 501,
                                                  approvedClientPins: [])

    init(allowedClientUID: uid_t = 501, approvedClientPins: [String] = []) {
        self.allowedClientUID = allowedClientUID
        self.approvedClientPins = approvedClientPins
    }

    static func validPin(_ pin: String) -> Bool {
        pin.utf8.count == 40 &&
            pin.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Check one connection's peer identity. Exact UID and exact CDHash pin are
    /// both required. A missing or invalid pin configuration denies everyone.
    func authorize(peerUID: uid_t, peerCDHash: String?) -> ServiceManagementDenial? {
        guard peerUID == allowedClientUID else { return .wrongAccount }
        guard !approvedClientPins.isEmpty,
              approvedClientPins.allSatisfy(Self.validPin) else {
            return .unconfigured
        }
        guard let pin = peerCDHash, Self.validPin(pin),
              approvedClientPins.contains(pin) else {
            return .unauthorizedPeer
        }
        return nil
    }
}

struct ServiceStatusSnapshot: Equatable {
    let report: ServiceHealthReport

    init(report: ServiceHealthReport) {
        self.report = report
    }

    /// Fixed response shapes. No paths, request text, credentials or raw errors
    /// can be present because every value comes from allowlisted fields.
    func object(for command: ServiceManagementCommand) -> [String: Any] {
        switch command {
        case .status:
            var fields: [String: Any] = [
                "version": 1,
                "result": "ok",
                "command": ServiceManagementCommand.status.rawValue,
                "label": ServicePaths.label,
                "identifier": ServicePaths.identifier,
                "state": report.state.rawValue,
                "reason": report.reason,
                "updatedAt": report.updatedAt,
                "launchAttempt": report.launchAttempt,
                "listenerLock": report.listenerLock,
                "capabilityCount": report.capabilities.count,
                "refreshStatus": report.refresh.status,
                "refreshFailureCount": report.refresh.failureCount,
            ]
            if report.refresh.lastSuccessAt != "none" && report.refresh.lastObservedAt != "none" {
                fields["refreshLastSuccessAt"] = report.refresh.lastSuccessAt
                fields["refreshLastObservedAt"] = report.refresh.lastObservedAt
            }
            return fields
        case .health:
            return [
                "version": 1,
                "result": "ok",
                "command": ServiceManagementCommand.health.rawValue,
                "label": ServicePaths.label,
                "state": report.state.rawValue,
                "reason": report.reason,
                "updatedAt": report.updatedAt,
                "launchAttempt": report.launchAttempt,
                "listenerLock": report.listenerLock,
                "capabilities": report.capabilities.map { ServiceHealth.summary($0) },
                "refreshStatus": report.refresh.status,
                "refreshLastSuccessAt": report.refresh.lastSuccessAt,
                "refreshLastObservedAt": report.refresh.lastObservedAt,
                "refreshFailureCount": report.refresh.failureCount,
            ]
        case .capabilities:
            let items: [[String: Any]] = report.capabilities.map { health in
                let descriptor = ServiceCapabilities.descriptor(for: health.id)
                return [
                    "id": health.id.rawValue,
                    "name": descriptor.name,
                    "state": health.state.rawValue,
                    "readOnly": health.readOnly,
                    "implemented": descriptor.implemented,
                    "authorization": health.authorization,
                ]
            }
            return [
                "version": 1,
                "result": "ok",
                "command": ServiceManagementCommand.capabilities.rawValue,
                "capabilities": items,
            ]
        }
    }
}

enum ServiceManagementProtocol {
    static let version = 1
    static let maxRequestBytes = 256
    static let maxResponseBytes = 2_048

    /// Parse one bounded request object. Only the single key `command` with an
    /// allowlisted read-only command is accepted.
    static func parse(_ data: Data) -> Result<ServiceManagementCommand, ServiceManagementDenial> {
        guard !data.isEmpty else { return .failure(.malformedRequest) }
        guard data.count <= maxRequestBytes else { return .failure(.tooLarge) }
        guard let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let object = parsed as? [String: Any] else {
            return .failure(.malformedRequest)
        }
        guard Set(object.keys) == ["command"] else {
            return .failure(.malformedRequest)
        }
        guard let raw = object["command"] as? String else {
            return .failure(.malformedRequest)
        }
        guard let command = ServiceManagementCommand(rawValue: raw) else {
            return .failure(.unknownCommand)
        }
        return .success(command)
    }

    static func response(command: ServiceManagementCommand,
                          snapshot: ServiceStatusSnapshot) -> Data? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: snapshot.object(for: command), options: [.sortedKeys]),
              data.count <= maxResponseBytes else {
            return nil
        }
        return data
    }

    static func errorResponse(_ denial: ServiceManagementDenial) -> Data {
        let object: [String: Any] = [
            "version": version,
            "result": "denied",
            "reason": denial.rawValue,
        ]
        return (try? JSONSerialization.data(withJSONObject: object,
                                            options: [.sortedKeys]))
            ?? Data("{\"reason\":\"denied\",\"result\":\"denied\",\"version\":1}".utf8)
    }
}

enum ServiceManagementPeer {
    /// Authenticate the connecting peer on the same socket using the peer UID
    /// and the kernel audit token. Exact CDHash pins only; no certificate trust
    /// fallback is used. Each failure stage keeps a fixed diagnostic category
    /// and the relevant OSStatus value so a denial is never collapsed into an
    /// unexplained boolean. No audit token bytes, paths or peer data are kept.
    static func evaluate(socket: Int32,
                         policy: ServiceManagementPolicy) -> ServicePeerAuthOutcome {
        guard policy.allowedClientUID != 0,
              policy.allowedClientUID != 0xffffffff else {
            return .denied(.unconfigured, stage: "policy")
        }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(socket, &uid, &gid) == 0 else {
            return .denied(.wrongAccount, stage: "peer_uid", errnoValue: errno)
        }
        guard uid == policy.allowedClientUID else {
            return .denied(.wrongAccount, stage: "peer_uid")
        }
        guard !policy.approvedClientPins.isEmpty,
              policy.approvedClientPins.allSatisfy(ServiceManagementPolicy.validPin) else {
            return .denied(.unconfigured, stage: "policy")
        }
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        let tokenResult = getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length)
        guard tokenResult == 0 else {
            return .denied(.unauthorizedPeer, stage: "peer_token", errnoValue: errno)
        }
        guard length == socklen_t(MemoryLayout<audit_token_t>.size) else {
            return .denied(.unauthorizedPeer, stage: "peer_token_length")
        }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: data] as CFDictionary
        var code: SecCode?
        let lookup = SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code)
        guard lookup == errSecSuccess, let code else {
            return .denied(.unauthorizedPeer, stage: "guest_lookup", osStatus: lookup)
        }
        let requirementText = policy.approvedClientPins
            .map { "cdhash H\"\($0)\"" }
            .joined(separator: " or ")
        var requirement: SecRequirement?
        let prepared = SecRequirementCreateWithString(requirementText as CFString,
                                                      SecCSFlags(), &requirement)
        guard prepared == errSecSuccess, let requirement else {
            return .denied(.unauthorizedPeer, stage: "requirement_compile",
                           osStatus: prepared)
        }
        let checked = SecCodeCheckValidity(code, SecCSFlags(), requirement)
        guard checked == errSecSuccess else {
            return .denied(.unauthorizedPeer, stage: "validity", osStatus: checked)
        }
        return .authorized
    }

    static func authorize(socket: Int32,
                          policy: ServiceManagementPolicy) -> ServiceManagementDenial? {
        evaluate(socket: socket, policy: policy).denial
    }
}

struct ServicePeerAuthDiagnostic: Equatable {
    let stage: String
    let osStatus: Int32?
    let errnoValue: Int32?
}

struct ServicePeerAuthOutcome: Equatable {
    let denial: ServiceManagementDenial?
    let diagnostic: ServicePeerAuthDiagnostic?

    static let authorized = ServicePeerAuthOutcome(denial: nil, diagnostic: nil)

    static func denied(_ denial: ServiceManagementDenial, stage: String,
                       osStatus: Int32? = nil, errnoValue: Int32? = nil)
        -> ServicePeerAuthOutcome {
        ServicePeerAuthOutcome(denial: denial,
            diagnostic: ServicePeerAuthDiagnostic(stage: stage,
                osStatus: osStatus, errnoValue: errnoValue))
    }
}

// MARK: Management connection lifecycle

// One read-only connection is handled with bounded deadlines. The accepted
// socket always gets SO_NOSIGPIPE before any response write so an abruptly
// disconnected client cannot terminate the service. Errors close only that
// connection; the process stays alive and the accept loop continues.
enum ServiceManagementServer {
    typealias Authorizer = (Int32, ServiceManagementPolicy) -> ServicePeerAuthOutcome
    typealias LogSink = (ServiceLogEvent, [(String, String)]) -> Void

    static let requestTimeoutNanoseconds: UInt64 = 2_000_000_000
    static let writeTimeoutNanoseconds: UInt64 = 2_000_000_000
    static let defaultLogSink: LogSink = { event, fields in
        ServiceLogger.emit(event: event, fields: fields)
    }

    /// Install per-socket protection against SIGPIPE on writes to a closed
    /// peer and set close-on-exec. Both settings are mandatory for handling.
    static func configureConnection(_ fd: Int32) -> Bool {
        var enabled: Int32 = 1
        let noSigpipe = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled,
                                   socklen_t(MemoryLayout<Int32>.size))
        let closeOnExec = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return noSigpipe == 0 && closeOnExec == 0
    }

    static func handleConnection(
        fd: Int32,
        evaluation: ServicePinPolicyEvaluation,
        capabilities: [ServiceCapabilityHealth],
        attempt: Int,
        authorizer: Authorizer = ServiceManagementPeer.evaluate,
        log: LogSink = defaultLogSink,
        now: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) -> Bool {
        guard configureConnection(fd) else {
            log(.management, [("result", "closed"), ("reason", "socket_setup_failed")])
            return false
        }
        let authorization = authorizer(fd, evaluation.policy)
        if let denial = authorization.denial {
            let reason = evaluation.reason ?? denial.rawValue
            var fields: [(String, String)] = [("result", "denied"), ("reason", reason)]
            if let diagnostic = authorization.diagnostic {
                fields.append(("stage", diagnostic.stage))
                if let osStatus = diagnostic.osStatus {
                    fields.append(("osstatus", String(osStatus)))
                }
                if let errnoValue = diagnostic.errnoValue {
                    fields.append(("errno", String(errnoValue)))
                }
            }
            log(.management, fields)
            _ = write(fd, data: ServiceManagementProtocol.errorResponse(denial), now: now)
            return false
        }
        guard let request = read(fd, now: now) else {
            log(.management, [("result", "denied"), ("reason", "malformed_request")])
            _ = write(fd,
                data: ServiceManagementProtocol.errorResponse(.malformedRequest), now: now)
            return false
        }
        switch ServiceManagementProtocol.parse(request) {
        case .failure(let failure):
            log(.management, [("result", "denied"), ("reason", failure.rawValue)])
            _ = write(fd, data: ServiceManagementProtocol.errorResponse(failure), now: now)
            return false
        case .success(let command):
            let report = ServiceHealthReport(
                state: .ready, reason: "none",
                updatedAt: ISO8601DateFormatter.service.string(from: Date()),
                launchAttempt: attempt, listenerLock: "held",
                capabilities: capabilities, refresh: CrimsonRefreshReader.current())
            let snapshot = ServiceStatusSnapshot(report: report)
            guard let response = ServiceManagementProtocol.response(command: command,
                                                                    snapshot: snapshot) else {
                _ = write(fd,
                    data: ServiceManagementProtocol.errorResponse(.malformedRequest), now: now)
                return false
            }
            log(.management, [("result", "ok"), ("command", command.rawValue)])
            return write(fd, data: response, now: now)
        }
    }

    static func read(_ fd: Int32, now: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds })
        -> Data? {
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 257)
        let deadline = now() + requestTimeoutNanoseconds
        while true {
            let current = now()
            guard current < deadline else { return nil }
            let remaining = Int32(min((deadline - current) / 1_000_000 + 1, 500))
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, remaining)
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { continue }
            if descriptor.revents & Int16(POLLNVAL) != 0 { return nil }
            let received = buffer.withUnsafeMutableBytes {
                Darwin.recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT)
            }
            if received < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return nil
            }
            if received == 0 { return output.isEmpty ? nil : output }
            guard output.count + received <= ServiceManagementProtocol.maxRequestBytes else {
                return Data(repeating: 0,
                            count: ServiceManagementProtocol.maxRequestBytes + 1)
            }
            output.append(contentsOf: buffer.prefix(received))
        }
    }

    @discardableResult
    static func write(_ fd: Int32, data: Data,
                      now: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) -> Bool {
        let deadline = now() + writeTimeoutNanoseconds
        var offset = 0
        while offset < data.count {
            let current = now()
            guard current < deadline else { return false }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, 500)
            if ready < 0 {
                if errno == EINTR { continue }
                return false
            }
            if ready == 0 { continue }
            if descriptor.revents & Int16(POLLNVAL) != 0 { return false }
            let sent = data.withUnsafeBytes {
                Darwin.send(fd, $0.baseAddress!.advanced(by: offset),
                            data.count - offset, MSG_DONTWAIT)
            }
            if sent < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return false
            }
            if sent == 0 { return false }
            offset += sent
        }
        _ = shutdown(fd, SHUT_WR)
        return true
    }
}

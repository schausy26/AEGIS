import Darwin
import Foundation
import Security

// Phase 5.2 persistent service support. Pure policy, lifecycle, health and
// LaunchAgent validation code used by the service agent and offline tests. No
// production LaunchAgent is installed or loaded by this file. No live listener,
// Messages access, permission or trust change happens here.

enum ServicePaths {
    static let userName = "AEGISaegis"
    static let uid: uid_t = 502
    static let home = "/Users/AEGISaegis"
    static let label = "com.aegis.conversation.service"
    static let identifier = "com.aegis.conversation.service"
    static let installedApp = "/Users/AEGISaegis/Applications/AEGIS Conversation Service.app"
    static let executable = installedApp + "/Contents/MacOS/AEGISMessaging"
    static let fingerprint = "354594a91293c355eebae71032f06735805c34d4"
    static let requirement =
        "identifier \"com.aegis.conversation.service\" and certificate root = H\"354594a91293c355eebae71032f06735805c34d4\""
    static let supportDirectory = home + "/Library/AEGIS Conversation Service"
    static let healthPath = supportDirectory + "/health.json"
    static let recoveryPath = supportDirectory + "/crash-recovery.json"
    // Signed external client-pin manifest. It lives in the private support
    // directory and is updated only by the operator account. The service pins
    // the Ed25519 public key at build time, so rotating client pins does not
    // require rebuilding the service or changing its CDHash.
    static let approvedClientsPath = supportDirectory + "/approved-clients.json"
    // The management socket is in a dedicated, owner-only directory outside
    // the UID 502 home. UID 501 receives only search on the directory and write
    // on the socket after supervised approval. Health and recovery files stay
    // private in the UID 502 support directory.
    static let socketDirectory = "/private/tmp/com.aegis.conversation.502"
    static let managementSocket = socketDirectory + "/management.sock"
    static let logPath = home + "/Library/Logs/AEGIS Conversation Service.log"
}

// MARK: Capability approval for the permanent service

enum ServiceActivationPolicy {
    /// Capabilities approved by this reviewed build for the permanent service.
    /// It is intentionally empty: an environment flag or an edited LaunchAgent
    /// cannot enable a capability that this build did not approve.
    static let approvedForPermanentService: Set<ServiceCapabilityID> = []

    /// Return the first capability that the environment tries to enable while
    /// this build does not approve it. Only the exact value "1" is an attempt.
    static func rejectedActivation(_ environment: [String: String]) -> ServiceCapabilityID? {
        for id in ServiceCapabilityID.allCases {
            let descriptor = ServiceCapabilities.descriptor(for: id)
            if ServiceRuntimeConfiguration(environment: environment).requests(descriptor),
               !approvedForPermanentService.contains(id) {
                return id
            }
        }
        return nil
    }

    static func capability(
        _ id: ServiceCapabilityID,
        environment: [String: String],
        killSwitchPath: String? = nil,
        probe: (String) -> Bool? = CrimsonSnapshotFeature.killSwitchPresent
    ) -> ServiceCapabilityHealth {
        ServiceHealth.capability(id,
            configuration: ServiceRuntimeConfiguration(environment: environment),
            killSwitchPath: killSwitchPath,
            approved: approvedForPermanentService,
            probe: probe)
    }

    static func all(
        environment: [String: String],
        probe: (String) -> Bool? = CrimsonSnapshotFeature.killSwitchPresent
    ) -> [ServiceCapabilityHealth] {
        ServiceHealth.all(configuration: ServiceRuntimeConfiguration(environment: environment),
            approved: approvedForPermanentService, probe: probe)
    }
}

// MARK: Stable signature verification

enum ServiceCodeVerification {
    /// Evaluate the stable designated requirement against the installed app
    /// executable. Exact peer CDHash pins elsewhere stay unchanged.
    static func verifyRequirement(
        path: String,
        requirement: String = ServicePaths.requirement
    ) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL,
                                          SecCSFlags(), &code) == errSecSuccess,
              let code else { return false }
        var request: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString,
                                             SecCSFlags(), &request) == errSecSuccess,
              let request else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(), request) == errSecSuccess
    }
}

// MARK: Resource ownership reporting

enum ServiceListenerLock {
    /// Health reports actual lock ownership, never a state guess.
    static func token(held: Bool) -> String {
        held ? "held" : "none"
    }
}

enum ServiceSocketCleanup {
    /// Remove only the socket that this process bound: same owner, socket type,
    /// device and inode. A replaced path is left untouched.
    static func unlinkIfOwned(path: String, device: dev_t, inode: ino_t,
                              owner: uid_t = geteuid()) -> Bool {
        var current = stat()
        guard lstat(path, &current) == 0,
              current.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
              current.st_uid == owner,
              current.st_dev == device,
              current.st_ino == inode else {
            return false
        }
        return unlink(path) == 0
    }
}

// MARK: Lifecycle state machine

enum ServiceLifecycleState: String, Equatable {
    case starting
    case ready
    case stopping
    case stopped
    case refused
    case crashLoopStopped = "crash_loop_stopped"
}

struct ServiceLifecycleEvent: Equatable {
    let state: ServiceLifecycleState
    let reason: String?
}

final class ServiceLifecycle {
    private(set) var state: ServiceLifecycleState = .starting
    private(set) var reason: String?
    private let onChange: (ServiceLifecycleEvent) -> Void

    init(onChange: @escaping (ServiceLifecycleEvent) -> Void = { _ in }) {
        self.onChange = onChange
    }

    var isTerminal: Bool {
        state == .stopped || state == .refused || state == .crashLoopStopped
    }

    @discardableResult
    func markReady() -> Bool {
        guard state == .starting else { return false }
        transition(.ready, reason: nil)
        return true
    }

    @discardableResult
    func beginShutdown() -> Bool {
        guard state == .ready || state == .starting else { return false }
        transition(.stopping, reason: nil)
        return true
    }

    @discardableResult
    func finishShutdown() -> Bool {
        guard state == .stopping else { return false }
        transition(.stopped, reason: nil)
        return true
    }

    @discardableResult
    func refuse(reason: ServiceStartupRefusal) -> Bool {
        guard !isTerminal else { return false }
        transition(.refused, reason: reason.rawValue)
        return true
    }

    @discardableResult
    func stopCrashLoop() -> Bool {
        guard !isTerminal else { return false }
        transition(.crashLoopStopped, reason: "crash_loop")
        return true
    }

    private func transition(_ next: ServiceLifecycleState, reason: String?) {
        state = next
        self.reason = reason
        onChange(ServiceLifecycleEvent(state: next, reason: reason))
    }
}

// MARK: Bounded crash recovery and restart backoff

struct ServiceRecoveryPolicy: Equatable {
    let windowSeconds: TimeInterval
    let maxLaunches: Int
    let backoffBaseMilliseconds: Int
    let backoffMaxMilliseconds: Int

    init(windowSeconds: TimeInterval = 600, maxLaunches: Int = 5,
         backoffBaseMilliseconds: Int = 1_000,
         backoffMaxMilliseconds: Int = 30_000) {
        self.windowSeconds = windowSeconds
        self.maxLaunches = maxLaunches
        self.backoffBaseMilliseconds = backoffBaseMilliseconds
        self.backoffMaxMilliseconds = backoffMaxMilliseconds
    }

    static let standard = ServiceRecoveryPolicy()
}

struct ServiceRecoveryState: Codable, Equatable {
    var launches: [Double] = []
}

enum ServiceRecoveryOutcome: Equatable {
    case start(attempt: Int, backoffMilliseconds: Int)
    case crashLoopStopped
}

enum ServiceRecovery {
    /// Attempt 1 has no delay. Attempt 2 waits the base delay. Each further
    /// attempt doubles until the policy maximum.
    static func backoffMilliseconds(attempt: Int,
                                    policy: ServiceRecoveryPolicy) -> Int {
        guard attempt > 1 else { return 0 }
        let exponent = min(attempt - 2, 20)
        let scaled = policy.backoffBaseMilliseconds * (1 << exponent)
        return min(policy.backoffMaxMilliseconds, scaled)
    }

    static func recordLaunch(state: inout ServiceRecoveryState, at time: Date,
                             policy: ServiceRecoveryPolicy) -> ServiceRecoveryOutcome {
        let now = time.timeIntervalSince1970
        let cutoff = now - policy.windowSeconds
        state.launches = state.launches.filter { $0 > cutoff && $0 <= now + 1 }
        if state.launches.count >= policy.maxLaunches {
            return .crashLoopStopped
        }
        state.launches.append(now)
        let attempt = state.launches.count
        return .start(attempt: attempt,
                      backoffMilliseconds: backoffMilliseconds(attempt: attempt, policy: policy))
    }

    static func reset(state: inout ServiceRecoveryState) {
        state.launches.removeAll()
    }
}

// MARK: Health reporting

struct ServiceRefreshStatus: Equatable {
    var status: String = "none"
    var lastSuccessAt: String = "none"
    var lastObservedAt: String = "none"
    var failureCount: Int = 0
}

struct ServiceHealthReport: Equatable {
    var state: ServiceLifecycleState = .starting
    var reason: String = "none"
    var updatedAt: String
    var launchAttempt: Int = 1
    var listenerLock: String = "none"
    var capabilities: [ServiceCapabilityHealth] = []
    var refresh: ServiceRefreshStatus = ServiceRefreshStatus()

    init(state: ServiceLifecycleState = .starting, reason: String = "none",
         updatedAt: String, launchAttempt: Int = 1, listenerLock: String = "none",
         capabilities: [ServiceCapabilityHealth] = [],
         refresh: ServiceRefreshStatus = ServiceRefreshStatus()) {
        self.state = state
        self.reason = reason
        self.updatedAt = updatedAt
        self.launchAttempt = launchAttempt
        self.listenerLock = listenerLock
        self.capabilities = capabilities
        self.refresh = refresh
    }

    private static func token(_ value: String) -> String? {
        ServiceLogger.safeToken(value)
    }

    /// Fixed keys only. Any value outside the allowlisted safe-token grammar
    /// rejects the whole report rather than writing untrusted text.
    fileprivate static func timestampOrNone(_ value: String) -> Bool {
        value == "none" || ISO8601DateFormatter.service.date(from: value) != nil
    }

    func jsonObject() -> [String: Any]? {
        guard let reasonToken = Self.token(reason),
              let lockToken = Self.token(listenerLock),
              let refreshStatus = Self.token(refresh.status),
              ISO8601DateFormatter.service.date(from: updatedAt) != nil,
              Self.timestampOrNone(refresh.lastSuccessAt),
              Self.timestampOrNone(refresh.lastObservedAt) else {
            return nil
        }
        let lastSuccess = refresh.lastSuccessAt
        let lastObserved = refresh.lastObservedAt
        let summaries = capabilities.map { ServiceHealth.summary($0) }
        guard summaries.allSatisfy({ summary in
            guard let equals = summary.firstIndex(of: "=") else { return false }
            return Self.token(String(summary[..<equals])) != nil &&
                Self.token(String(summary[summary.index(after: equals)...])) != nil
        }) else { return nil }
        return [
            "version": 1,
            "label": ServicePaths.label,
            "identifier": ServicePaths.identifier,
            "state": state.rawValue,
            "reason": reasonToken,
            "updatedAt": updatedAt,
            "launchAttempt": launchAttempt,
            "listenerLock": lockToken,
            "capabilities": summaries,
            "refreshStatus": refreshStatus,
            "refreshLastSuccessAt": lastSuccess,
            "refreshLastObservedAt": lastObserved,
            "refreshFailureCount": refresh.failureCount,
        ]
    }

    func encoded() -> Data? {
        guard let object = jsonObject(),
              let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.sortedKeys]),
              data.count <= ServiceHealthStore.maxBytes else {
            return nil
        }
        return data
    }
}

extension ISO8601DateFormatter {
    static let service: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()
}

enum ServiceHealthStoreError: Error, Equatable {
    case unsafeDirectory
    case unsafeFile
    case directoryUnavailable
    case malformed
    case tooLarge
    case writeFailed
}

enum ServiceRecoveryStoreError: Error, Equatable {
    case unsafeFile
    case malformed
}

enum ServiceHealthStore {
    static let maxBytes = 4_096

    static func requirePrivateDirectory(_ path: String,
                                        owner: uid_t = geteuid()) throws {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == owner,
              info.st_mode & 0o7777 == 0o700 else {
            throw ServiceHealthStoreError.unsafeDirectory
        }
    }

    @discardableResult
    static func ensureDirectory(_ path: String,
                                owner: uid_t = geteuid()) throws -> String {
        var info = stat()
        if lstat(path, &info) == 0 {
            try requirePrivateDirectory(path, owner: owner)
            return path
        }
        guard errno == ENOENT else { throw ServiceHealthStoreError.unsafeDirectory }
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else {
            throw ServiceHealthStoreError.directoryUnavailable
        }
        try requirePrivateDirectory(path, owner: owner)
        return path
    }

    static func write(_ report: ServiceHealthReport, to path: String,
                      afterWrite: (() -> Void)? = nil) throws {
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
        try requirePrivateDirectory(directory)
        // A pre-existing symlink or special file is refused, not followed.
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  existing.st_uid == geteuid(),
                  existing.st_nlink == 1 else {
                throw ServiceHealthStoreError.unsafeFile
            }
        } else if errno != ENOENT {
            throw ServiceHealthStoreError.unsafeFile
        }
        guard let data = report.encoded() else {
            throw ServiceHealthStoreError.malformed
        }
        let temporary = path + ".tmp-\(getpid())-\(UUID().uuidString)"
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ServiceHealthStoreError.writeFailed }
        var renamed = false
        defer {
            if !renamed {
                unlink(temporary)
            }
        }
        let written = data.withUnsafeBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return -1 }
            return Darwin.write(fd, base, data.count)
        }
        guard written == data.count, fsync(fd) == 0 else {
            close(fd)
            throw ServiceHealthStoreError.writeFailed
        }
        close(fd)
        afterWrite?()
        guard rename(temporary, path) == 0 else {
            throw ServiceHealthStoreError.writeFailed
        }
        renamed = true
        try requirePrivateDirectory(directory)
        guard try read(from: path).report.state == report.state else {
            throw ServiceHealthStoreError.writeFailed
        }
    }

    static func read(from path: String) throws
        -> (report: ServiceHealthReport, updatedAt: Date) {
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
        try requirePrivateDirectory(directory)
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ServiceHealthStoreError.unsafeFile }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0,
              before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              before.st_uid == geteuid(),
              before.st_nlink == 1,
              before.st_mode & 0o022 == 0,
              before.st_size > 0,
              before.st_size <= maxBytes else {
            throw ServiceHealthStoreError.unsafeFile
        }
        var data = Data(count: Int(before.st_size))
        let total = data.count
        var offset = 0
        while offset < total {
            let count = data.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), total - offset)
            }
            if count <= 0 { throw ServiceHealthStoreError.unsafeFile }
            offset += count
        }
        var after = stat()
        guard fstat(fd, &after) == 0,
              after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw ServiceHealthStoreError.unsafeFile
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let object = parsed as? [String: Any] else {
            throw ServiceHealthStoreError.malformed
        }
        guard let report = try parse(object), let updated = ISO8601DateFormatter.service.date(
            from: report.updatedAt) else {
            throw ServiceHealthStoreError.malformed
        }
        return (report, updated)
    }

    private static func parse(_ object: [String: Any])
        throws -> ServiceHealthReport? {
        let allowed: Set<String> = ["version", "label", "identifier", "state", "reason",
            "updatedAt", "launchAttempt", "listenerLock", "capabilities", "refreshStatus",
            "refreshLastSuccessAt", "refreshLastObservedAt", "refreshFailureCount"]
        guard Set(object.keys) == allowed,
              object["version"] as? Int == 1,
              object["label"] as? String == ServicePaths.label,
              object["identifier"] as? String == ServicePaths.identifier,
              let stateRaw = object["state"] as? String,
              let state = ServiceLifecycleState(rawValue: stateRaw),
              let reason = object["reason"] as? String,
              ServiceLogger.safeToken(reason) != nil,
              let updatedAt = object["updatedAt"] as? String,
              ISO8601DateFormatter.service.date(from: updatedAt) != nil,
              let launchAttempt = object["launchAttempt"] as? Int,
              launchAttempt >= 0,
              let lock = object["listenerLock"] as? String,
              ServiceLogger.safeToken(lock) != nil,
              let summaries = object["capabilities"] as? [String],
              let refreshStatus = object["refreshStatus"] as? String,
              ServiceLogger.safeToken(refreshStatus) != nil,
              let lastSuccess = object["refreshLastSuccessAt"] as? String,
              ServiceHealthReport.timestampOrNone(lastSuccess),
              let lastObserved = object["refreshLastObservedAt"] as? String,
              ServiceHealthReport.timestampOrNone(lastObserved),
              let failureCount = object["refreshFailureCount"] as? Int,
              failureCount >= 0 else {
            return nil
        }
        var capabilities: [ServiceCapabilityHealth] = []
        for summary in summaries {
            guard let equals = summary.firstIndex(of: "=") else { return nil }
            let idRaw = String(summary[..<equals])
            let stateRaw = String(summary[summary.index(after: equals)...])
            guard let id = ServiceCapabilityID(rawValue: idRaw),
                  let state = ServiceCapabilityState(rawValue: stateRaw) else { return nil }
            let descriptor = ServiceCapabilities.descriptor(for: id)
            capabilities.append(ServiceCapabilityHealth(id: id, state: state,
                readOnly: descriptor.readOnly, authorization: descriptor.authorization))
        }
        let refresh = ServiceRefreshStatus(status: refreshStatus,
            lastSuccessAt: lastSuccess, lastObservedAt: lastObserved,
            failureCount: failureCount)
        return ServiceHealthReport(state: state, reason: reason, updatedAt: updatedAt,
            launchAttempt: launchAttempt, listenerLock: lock,
            capabilities: capabilities, refresh: refresh)
    }

    /// The stopped or refused health report must describe no held listener
    /// lock. A running report describes the actual held lock token.
    static func cleanupReport(state: ServiceLifecycleState, reason: String,
                              lockHeld: Bool, capabilities: [ServiceCapabilityHealth],
                              launchAttempt: Int, at: Date = Date()) -> ServiceHealthReport {
        return ServiceHealthReport(state: state, reason: reason,
            updatedAt: ISO8601DateFormatter.service.string(from: at),
            launchAttempt: launchAttempt,
            listenerLock: ServiceListenerLock.token(held: lockHeld),
            capabilities: capabilities)
    }

    /// Health is stale when the service stopped updating it. A stale report is
    /// never treated as evidence of a live service.
    static func isStale(_ updatedAt: Date, now: Date = Date(),
                        maxAge: TimeInterval = 30) -> Bool {
        let age = now.timeIntervalSince(updatedAt)
        return age > maxAge || age < -5
    }
}

enum ServiceRecoveryStore {
    static let maxBytes = 8_192

    static func load(from path: String) throws -> ServiceRecoveryState? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw ServiceRecoveryStoreError.unsafeFile
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == geteuid(),
              info.st_nlink == 1,
              info.st_mode & 0o022 == 0,
              info.st_size > 0,
              info.st_size <= maxBytes else {
            throw ServiceRecoveryStoreError.unsafeFile
        }
        var data = Data(count: Int(info.st_size))
        let total = data.count
        var offset = 0
        while offset < total {
            let count = data.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), total - offset)
            }
            if count <= 0 { throw ServiceRecoveryStoreError.unsafeFile }
            offset += count
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let object = parsed as? [String: Any],
              Set(object.keys) == ["version", "launches"],
              object["version"] as? Int == 1,
              let launches = object["launches"] as? [Double],
              launches.count <= 100,
              launches.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw ServiceRecoveryStoreError.malformed
        }
        return ServiceRecoveryState(launches: launches)
    }

    static func save(_ state: ServiceRecoveryState, to path: String) throws {
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
        try ServiceHealthStore.requirePrivateDirectory(directory)
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  existing.st_uid == geteuid(),
                  existing.st_nlink == 1 else {
                throw ServiceRecoveryStoreError.unsafeFile
            }
        } else if errno != ENOENT {
            throw ServiceRecoveryStoreError.unsafeFile
        }
        let object: [String: Any] = [
            "version": 1,
            "launches": Array(state.launches.prefix(100)),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.sortedKeys]),
              data.count <= maxBytes else {
            throw ServiceRecoveryStoreError.malformed
        }
        let temporary = path + ".tmp-\(getpid())-\(UUID().uuidString)"
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ServiceRecoveryStoreError.unsafeFile }
        var renamed = false
        defer { if !renamed { unlink(temporary) } }
        let written = data.withUnsafeBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return -1 }
            return Darwin.write(fd, base, data.count)
        }
        guard written == data.count, fsync(fd) == 0 else {
            close(fd)
            throw ServiceRecoveryStoreError.unsafeFile
        }
        close(fd)
        guard rename(temporary, path) == 0 else {
            throw ServiceRecoveryStoreError.unsafeFile
        }
        renamed = true
    }
}

// MARK: Startup gate

enum ServiceStartupRefusal: String, Equatable {
    case wrongAccount = "wrong_account"
    case wrongExecutable = "wrong_executable"
    case signatureInvalid = "signature_invalid"
    case unapprovedCapability = "unapproved_capability"
    case listenerBusy = "listener_busy"
    case listenerLockUnavailable = "listener_lock_unavailable"
}

enum ServiceLockResult: Equatable {
    case acquired
    case busy
    case unavailable
}

enum ServiceStartupResult: Equatable {
    case allowed
    case refused(ServiceStartupRefusal)
}

enum ServiceStartupGate {
    static func check(
        uid: uid_t,
        euid: uid_t,
        userName: String,
        homeDirectory: String,
        executablePath: String,
        environment: [String: String],
        verifySignature: (String) -> Bool,
        acquireListenerLock: () -> ServiceLockResult
    ) -> ServiceStartupResult {
        guard uid == ServicePaths.uid, euid == ServicePaths.uid,
              userName == ServicePaths.userName,
              homeDirectory == ServicePaths.home else {
            return .refused(.wrongAccount)
        }
        let standardized = URL(fileURLWithPath: executablePath).standardizedFileURL.path
        guard standardized == ServicePaths.executable else {
            return .refused(.wrongExecutable)
        }
        guard verifySignature(standardized) else {
            return .refused(.signatureInvalid)
        }
        guard ServiceActivationPolicy.rejectedActivation(environment) == nil else {
            return .refused(.unapprovedCapability)
        }
        switch acquireListenerLock() {
        case .acquired: return .allowed
        case .busy: return .refused(.listenerBusy)
        case .unavailable: return .refused(.listenerLockUnavailable)
        }
    }
}

// MARK: LaunchAgent configuration

enum ServiceLaunchAgent {
    static let throttleSeconds = 10

    static func propertyList(executablePath: String = ServicePaths.executable) -> [String: Any] {
        [
            "Label": ServicePaths.label,
            "ProgramArguments": [executablePath, "--service"],
            // Controlled start: the operator starts the job after review.
            // SuccessfulExit implies RunAtLoad in launchd.plist(5).
            // AfterInitialDemand defers keep-alive checks until the first
            // demand (launchctl kickstart), so loading the job does not start
            // it and abnormal exits still restart after a deliberate start.
            "RunAtLoad": false,
            "KeepAlive": ["SuccessfulExit": false, "AfterInitialDemand": true],
            "ThrottleInterval": throttleSeconds,
            "ExitTimeOut": 10,
            "ProcessType": "Background",
            "LimitLoadToSessionType": "Aqua",
            "AbandonProcessGroup": false,
            "Umask": 0o077,
            "WorkingDirectory": ServicePaths.home,
            "StandardOutPath": ServicePaths.logPath,
            "StandardErrorPath": ServicePaths.logPath,
            // No capability switch is present. The service refuses activation
            // flags anyway.
            "EnvironmentVariables": ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
        ]
    }

    enum ValidationError: String, Equatable {
        case wrongLabel
        case wrongProgram
        case runAtLoadEnabled
        case keepAliveInvalid
        case keepAliveInitialDemandMissing
        case throttleTooLow
        case capabilityVariable
        case unknownEnvironment
        case unsafePath
        case unsafeUmask
        case unknownKey
    }

    static let allowedKeys: Set<String> = [
        "Label", "ProgramArguments", "RunAtLoad", "KeepAlive", "ThrottleInterval",
        "ExitTimeOut", "ProcessType", "LimitLoadToSessionType", "AbandonProcessGroup",
        "Umask", "WorkingDirectory", "StandardOutPath", "StandardErrorPath",
        "EnvironmentVariables",
    ]

    static let allowedEnvironmentKeys: Set<String> = ["PATH"]
    static let allowedPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    static func validate(_ plist: [String: Any],
                         expectedExecutable: String = ServicePaths.executable)
        -> [ValidationError] {
        var errors: [ValidationError] = []
        if Set(plist.keys).union(allowedKeys) != allowedKeys {
            errors.append(.unknownKey)
        }
        if plist["Label"] as? String != ServicePaths.label {
            errors.append(.wrongLabel)
        }
        if let arguments = plist["ProgramArguments"] as? [String],
           arguments == [expectedExecutable, "--service"] {
            // Expected fixed program and controlled mode.
        } else {
            errors.append(.wrongProgram)
        }
        if plist["RunAtLoad"] as? Bool != false {
            errors.append(.runAtLoadEnabled)
        }
        if let keepAlive = plist["KeepAlive"] as? [String: Any],
           keepAlive["SuccessfulExit"] as? Bool == false {
            if keepAlive["AfterInitialDemand"] as? Bool == true,
               keepAlive.count == 2 {
                // Restart on abnormal exit only after an explicit start;
                // loading the job does not start it.
            } else if keepAlive["AfterInitialDemand"] == nil {
                errors.append(.keepAliveInitialDemandMissing)
            } else {
                errors.append(.keepAliveInvalid)
            }
        } else {
            errors.append(.keepAliveInvalid)
        }
        if let throttle = plist["ThrottleInterval"] as? Int,
           throttle >= throttleSeconds {
            // Fine.
        } else {
            errors.append(.throttleTooLow)
        }
        if let environment = plist["EnvironmentVariables"] as? [String: String] {
            let capabilityVariables = Set(ServiceCapabilityID.allCases.map {
                ServiceCapabilities.descriptor(for: $0).enableVariable
            }).union(["AEGIS_CRIMSON_SNAPSHOT", "AEGIS_LOCAL_INFERENCE"])
            for key in environment.keys {
                if capabilityVariables.contains(key) || key.uppercased().contains("CRIMSON") {
                    errors.append(.capabilityVariable)
                } else if !allowedEnvironmentKeys.contains(key) {
                    errors.append(.unknownEnvironment)
                }
            }
            if environment["PATH"] != allowedPath {
                errors.append(.unknownEnvironment)
            }
        } else {
            errors.append(.unknownEnvironment)
        }
        if plist["WorkingDirectory"] as? String != ServicePaths.home ||
            plist["StandardOutPath"] as? String != ServicePaths.logPath ||
            plist["StandardErrorPath"] as? String != ServicePaths.logPath {
            errors.append(.unsafePath)
        }
        if let umask = plist["Umask"] as? Int, umask == 0o077 {
            // Private files by default.
        } else {
            errors.append(.unsafeUmask)
        }
        if let exitTimeout = plist["ExitTimeOut"] as? Int, exitTimeout >= 0,
           exitTimeout <= 30,
           plist["ProcessType"] as? String == "Background",
           plist["LimitLoadToSessionType"] as? String == "Aqua",
           plist["AbandonProcessGroup"] as? Bool == false {
            // Bounded stop and background session policy.
        } else {
            errors.append(.unknownKey)
        }
        return errors
    }

    static func plistData(executablePath: String = ServicePaths.executable) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: propertyList(executablePath: executablePath),
            format: .xml, options: 0)
    }
}

// Metadata only. No access to the browser, page contents or session.
enum CrimsonRefreshReader {
    static func current() -> ServiceRefreshStatus {
        guard getuid() == ServicePaths.uid, CrimsonSnapshotFeature.isEnabled() else { return .init() }
        return read(path: "/Users/Shared/AEGIS Crimson Snapshot/refresh-status.json", now: Date())
    }

    private struct Record: Codable {
        let version: Int
        let status: String
        let lastAttemptAt: String
        let lastSuccessAt: String?
        let lastObservedAt: String?
        let failureCount: UInt32
        let nextDueAt: String
    }

    static func read(path: String, now: Date) -> ServiceRefreshStatus {
        let policy = CrimsonSnapshotPolicy(path: path, maxBytes: 4096)
        let format = ISO8601DateFormatter.service
        func parse(_ text: String) -> Date? {
            guard text.utf8.count == 24, let date = format.date(from: text),
                  format.string(from: date) == text else { return nil }
            return date
        }
        guard let file = try? CrimsonSnapshotReader.readWithMetadata(policy, privateMode: true),
              let object = try? JSONSerialization.jsonObject(with: file.data) as? [String: Any],
              Set(object.keys) == ["version", "status", "lastAttemptAt", "lastSuccessAt",
                                   "lastObservedAt", "failureCount", "nextDueAt"],
              let r = try? JSONDecoder().decode(Record.self, from: file.data),
              r.version == 1, let attempt = parse(r.lastAttemptAt), let due = parse(r.nextDueAt),
              attempt <= now, file.modifiedAt <= now, due > attempt,
              due.timeIntervalSince(attempt) <= 300.001 else { return .init() }
        let failures = Int(r.failureCount)
        let late = now.timeIntervalSince(due) > 10 || now.timeIntervalSince(file.modifiedAt) > 310
        if r.status == "NONE" {
            guard r.lastSuccessAt == nil, r.lastObservedAt == nil, failures > 0 else { return .init() }
            return .init(status: late ? "stale" : "unavailable", failureCount: failures)
        }
        guard ["CURRENT", "STALE"].contains(r.status),
              let last = r.lastSuccessAt, let success = parse(last),
              let observed = r.lastObservedAt, let observation = parse(observed),
              observation <= success, success <= attempt,
              failures > 0 || attempt == success else { return .init() }
        let expired = late || r.status == "STALE" || now.timeIntervalSince(observation) > 300
        return .init(status: expired ? "stale" : (failures > 0 ? "unavailable" : "current"),
                     lastSuccessAt: last, lastObservedAt: observed, failureCount: failures)
    }
}

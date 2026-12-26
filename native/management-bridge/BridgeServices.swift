import AppKit
import Darwin
import Foundation

enum PresenceState: String {
    case observed
    case notObserved = "not_observed"
    case unavailable

    var label: String {
        switch self {
        case .observed: return "Observed"
        case .notObserved: return "Not observed"
        case .unavailable: return "Unavailable"
        }
    }
}

struct PresenceSnapshot: Equatable {
    let freebuff: PresenceState
    let fixedPing: PresenceState
    let conversationPilot: PresenceState

    static let unavailable = PresenceSnapshot(
        freebuff: .unavailable,
        fixedPing: .unavailable,
        conversationPilot: .unavailable
    )

    var summary: String {
        "freebuff:\(freebuff.rawValue),fixed_ping:\(fixedPing.rawValue),conversation_pilot:\(conversationPilot.rawValue)"
    }
}

protocol PresenceProviding {
    func snapshot() -> PresenceSnapshot
}

final class MockPresenceProvider: PresenceProviding {
    var value: PresenceSnapshot

    init(value: PresenceSnapshot = PresenceSnapshot(
        freebuff: .observed,
        fixedPing: .notObserved,
        conversationPilot: .unavailable
    )) {
        self.value = value
    }

    func snapshot() -> PresenceSnapshot { value }
}

/// Read-only NSWorkspace indicator sampling for the same three bundle IDs as the
/// verified Account Status preview. Presence is informational and never authorizes.
final class LivePresenceProvider: PresenceProviding {
    func snapshot() -> PresenceSnapshot {
        let applications: [NSRunningApplication]
        if Thread.isMainThread {
            applications = NSWorkspace.shared.runningApplications
        } else {
            applications = DispatchQueue.main.sync {
                NSWorkspace.shared.runningApplications
            }
        }
        var freebuff = false
        var fixedPing = false
        var pilot = false
        for application in applications where !application.isTerminated {
            guard let identifier = application.bundleIdentifier else { continue }
            if identifier == "com.freebuff.desktop" { freebuff = true }
            if identifier == "com.aegis.messaging.fixed-ping-login.dev" { fixedPing = true }
            if identifier.hasPrefix("com.aegis.phase25.pilot.") { pilot = true }
        }
        return PresenceSnapshot(
            freebuff: freebuff ? .observed : .notObserved,
            fixedPing: fixedPing ? .observed : .notObserved,
            conversationPilot: pilot ? .observed : .notObserved
        )
    }
}

enum ListenerProbeResult: String {
    case lockHeld = "lock_held"
    case notDetected = "not_detected"
    case unavailable

    var summary: String {
        switch self {
        case .lockHeld: return "Listener lock held"
        case .notDetected: return "Listener lock not held"
        case .unavailable: return "Unavailable"
        }
    }
}

struct ListenerInspector {
    let stateDirectory: String
    let expectedOwner: uid_t

    /// Verifies the protected Fixed Ping state directory and lock file, then probes
    /// the shared flock without changing the file. A held lock is evidence that a
    /// listener holds the lock; it does not prove Messages access or readiness.
    func inspectFixedPing() -> ListenerProbeResult {
        var directoryInfo = stat()
        guard lstat(stateDirectory, &directoryInfo) == 0,
              (directoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              directoryInfo.st_uid == expectedOwner,
              (directoryInfo.st_mode & 0o7777) == 0o700 else {
            return .unavailable
        }
        let lockPath = stateDirectory + "/listener.lock"
        var lockInfo = stat()
        guard lstat(lockPath, &lockInfo) == 0,
              (lockInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              lockInfo.st_uid == expectedOwner,
              lockInfo.st_nlink == 1,
              (lockInfo.st_mode & 0o7777) == 0o600 else {
            return .unavailable
        }
        let expected = BridgeFileIdentity(lockInfo)
        let fd = open(lockPath, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return .unavailable }
        defer { close(fd) }
        var openedInfo = stat()
        guard fstat(fd, &openedInfo) == 0,
              BridgeFileIdentity(openedInfo) == expected else {
            return .unavailable
        }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            var unchanged = stat()
            guard lstat(lockPath, &unchanged) == 0,
                  BridgeFileIdentity(unchanged) == expected else {
                return .unavailable
            }
            return .notDetected
        }
        return errno == EWOULDBLOCK ? .lockHeld : .unavailable
    }
}

enum ServiceAvailability {
    case available
    case unavailable
}

struct ServiceControlResult: Equatable {
    let success: Bool
    let category: BridgeCategory
    let state: String
    let changed: Bool
    let controller: String
}

protocol ServiceControlling: AnyObject {
    var controllerKind: String { get }
    func availability(of service: ApprovedService) -> ServiceAvailability
    func state(of service: ApprovedService) -> String
    func perform(_ action: ServiceAction, on service: ApprovedService) -> ServiceControlResult
    func health() -> Bool
}

/// Live service controls are not activated in Phase 2.7. Every typed attempt
/// returns approval_required and no process is touched.
final class LockedServiceController: ServiceControlling {
    let controllerKind = "locked"

    func availability(of service: ApprovedService) -> ServiceAvailability { .available }
    func state(of service: ApprovedService) -> String { "unmanaged" }
    func health() -> Bool { true }

    func perform(_ action: ServiceAction, on service: ApprovedService) -> ServiceControlResult {
        ServiceControlResult(
            success: false,
            category: .approvalRequired,
            state: "unchanged",
            changed: false,
            controller: controllerKind
        )
    }
}

/// Disposable in-memory services for tests and development only. It never starts,
/// stops, or signals an operating-system process.
final class MockServiceController: ServiceControlling {
    private struct Entry {
        var available: Bool
        var running: Bool
        var instance: Int
        var nextFailure: BridgeCategory?
    }

    let controllerKind = "mock"
    private let lock = NSLock()
    private var entries: [ApprovedService: Entry] = [:]
    private var delaysMs: [ApprovedService: Int] = [:]
    private var operationCounts: [ApprovedService: Int] = [:]

    init(
        available: Set<ApprovedService> = Set(ApprovedService.allCases),
        running: Set<ApprovedService> = []
    ) {
        for service in ApprovedService.allCases {
            entries[service] = Entry(
                available: available.contains(service),
                running: running.contains(service),
                instance: running.contains(service) ? 1 : 0,
                nextFailure: nil
            )
        }
    }

    func setAvailable(_ available: Bool, for service: ApprovedService) {
        lock.lock()
        entries[service]?.available = available
        lock.unlock()
    }

    func setRunning(_ running: Bool, for service: ApprovedService) {
        lock.lock()
        entries[service]?.running = running
        if running, let instance = entries[service]?.instance, instance == 0 {
            entries[service]?.instance = 1
        }
        lock.unlock()
    }

    func failNext(_ category: BridgeCategory, for service: ApprovedService) {
        lock.lock()
        entries[service]?.nextFailure = category
        lock.unlock()
    }

    func setDelayMs(_ delayMs: Int, for service: ApprovedService) {
        lock.lock()
        delaysMs[service] = max(0, delayMs)
        lock.unlock()
    }

    func operationCount(for service: ApprovedService) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return operationCounts[service] ?? 0
    }

    func instanceNumber(for service: ApprovedService) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries[service]?.instance ?? 0
    }

    func availability(of service: ApprovedService) -> ServiceAvailability {
        lock.lock()
        defer { lock.unlock() }
        return entries[service]?.available == true ? .available : .unavailable
    }

    func state(of service: ApprovedService) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[service] else { return "unavailable" }
        if !entry.available { return "unavailable" }
        return entry.running ? "running" : "stopped"
    }

    func health() -> Bool { true }

    func perform(_ action: ServiceAction, on service: ApprovedService) -> ServiceControlResult {
        lock.lock()
        let delayMs = delaysMs[service] ?? 0
        lock.unlock()
        if delayMs > 0 {
            usleep(UInt32(delayMs) * 1_000)
        }

        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[service] else {
            return ServiceControlResult(
                success: false, category: .serviceUnavailable,
                state: "unavailable", changed: false, controller: controllerKind
            )
        }
        operationCounts[service, default: 0] += 1
        guard entry.available else {
            entries[service] = entry
            return ServiceControlResult(
                success: false, category: .serviceUnavailable,
                state: "unavailable", changed: false, controller: controllerKind
            )
        }
        if let failure = entry.nextFailure {
            entry.nextFailure = nil
            entries[service] = entry
            return ServiceControlResult(
                success: false, category: failure,
                state: entry.running ? "running" : "stopped",
                changed: false, controller: controllerKind
            )
        }
        var changed = false
        switch action {
        case .start:
            if !entry.running {
                entry.running = true
                entry.instance += 1
                changed = true
            }
        case .stop:
            if entry.running {
                entry.running = false
                changed = true
            }
        case .restart:
            entry.running = true
            entry.instance += 1
            changed = true
        }
        entries[service] = entry
        return ServiceControlResult(
            success: true,
            category: .ok,
            state: entry.running ? "running" : "stopped",
            changed: changed,
            controller: controllerKind
        )
    }
}

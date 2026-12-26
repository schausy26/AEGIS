import Foundation

enum ConnectionPhase: String {
    case connecting
    case connected
    case stale
    case unavailable

    var label: String {
        switch self {
        case .connecting: return "CONNECTING"
        case .connected: return "CONNECTED"
        case .stale: return "STALE"
        case .unavailable: return "UNAVAILABLE"
        }
    }
}

/// Pure heartbeat freshness state. The caller supplies monotonic milliseconds.
struct HeartbeatMonitor {
    let staleAfterMs: Int64
    private(set) var lastSuccessAtMs: Int64?
    private(set) var lastAttemptAtMs: Int64?
    private(set) var lastFailure: BridgeCategory?
    private(set) var phase: ConnectionPhase = .connecting

    init(staleAfterMs: Int64) {
        self.staleAfterMs = max(1, staleAfterMs)
    }

    mutating func recordSuccess(atMs: Int64) {
        lastSuccessAtMs = atMs
        lastAttemptAtMs = atMs
        lastFailure = nil
        phase = .connected
    }

    mutating func recordFailure(_ category: BridgeCategory, atMs: Int64) {
        lastAttemptAtMs = atMs
        lastFailure = category
        switch category {
        case .deadlineExceeded:
            phase = lastSuccessAtMs == nil ? .unavailable : .stale
        case .unavailable, .wrongAccount, .authenticationFailed, .signatureInvalid, .connectionClosed:
            phase = .unavailable
        default:
            phase = lastSuccessAtMs == nil ? .unavailable : .stale
        }
        refresh(atMs: atMs)
    }

    mutating func refresh(atMs: Int64) {
        guard phase == .connected, let last = lastSuccessAtMs else { return }
        if atMs - last > staleAfterMs {
            phase = .stale
        }
    }
}

struct ActivityEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let operation: String
    let outcome: String
    let category: BridgeCategory
    let detail: String
}

struct DiagnosticOutput: Equatable {
    let operation: BridgeOperation
    let result: BridgeCallResult
    let timestamp: Date
}

struct ManagerSnapshot {
    var phase: ConnectionPhase = .connecting
    var lastSuccessAt: Date?
    var lastAttemptAt: Date?
    var lastError: BridgeCategory?
    var statusError: BridgeCategory?
    var heartbeatIntervalMs: Int = 2_000
    var staleAfterMs: Int64 = 6_000
    var statusFields: [String: String] = [:]
    var readinessFields: [String: String] = [:]
    var diagnosticOutput: DiagnosticOutput?
    var activity: [ActivityEntry] = []
    var isPreview: Bool = false
}

final class BridgeManagerSession {
    static let maximumActivity = 80

    let client: BridgeClient
    let heartbeatIntervalMs: Int
    let staleAfterMs: Int64

    private let workQueue = DispatchQueue(label: "com.aegis.management-bridge.manager.work")
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var monitor: HeartbeatMonitor
    private var snapshot = ManagerSnapshot()
    private var running = false

    var onUpdate: ((ManagerSnapshot) -> Void)?

    init(
        client: BridgeClient,
        heartbeatIntervalMs: Int = 2_000,
        staleAfterMs: Int64 = 6_000
    ) {
        self.client = client
        self.heartbeatIntervalMs = max(100, heartbeatIntervalMs)
        self.staleAfterMs = max(1, staleAfterMs)
        self.monitor = HeartbeatMonitor(staleAfterMs: staleAfterMs)
        self.snapshot.heartbeatIntervalMs = self.heartbeatIntervalMs
        self.snapshot.staleAfterMs = self.staleAfterMs
    }

    func start() {
        lock.lock()
        if running {
            lock.unlock()
            return
        }
        running = true
        lock.unlock()

        let source = DispatchSource.makeTimerSource(queue: workQueue)
        source.schedule(deadline: .now(), repeating: .milliseconds(heartbeatIntervalMs))
        source.setEventHandler { [weak self] in
            self?.poll(force: false)
        }
        lock.lock()
        timer = source
        lock.unlock()
        source.resume()
    }

    func stop() {
        lock.lock()
        running = false
        let source = timer
        timer = nil
        lock.unlock()
        source?.cancel()
    }

    func refreshNow() {
        workQueue.async { [weak self] in
            self?.poll(force: true)
        }
    }

    func currentSnapshot() -> ManagerSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    func runDiagnostic(_ operation: BridgeOperation) {
        guard operation.isDiagnostic else { return }
        workQueue.async { [weak self] in
            self?.performDiagnostic(operation)
        }
    }

    func attemptService(_ action: ServiceAction, service: ApprovedService) {
        workQueue.async { [weak self] in
            self?.performService(action, service: service)
        }
    }

    private func poll(force: Bool) {
        let nowMs = monotonicMilliseconds()
        lock.lock()
        let active = running
        let previousPhase = snapshot.phase
        let previousError = snapshot.lastError
        let hadStatus = !snapshot.statusFields.isEmpty
        lock.unlock()
        guard active else { return }

        let heartbeat = client.call(.heartbeat)
        var status: BridgeCallResult?
        var readiness: BridgeCallResult?
        if heartbeat.ok {
            status = client.call(.status)
            if force || previousPhase != .connected || !hadStatus {
                readiness = client.call(.checkReadiness)
            }
        }
        let nowDate = Date()

        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        var activityToAdd: ActivityEntry?
        if heartbeat.ok {
            monitor.recordSuccess(atMs: nowMs)
            snapshot.lastSuccessAt = nowDate
            snapshot.lastAttemptAt = nowDate
            snapshot.lastError = nil
            snapshot.phase = .connected
            if let status {
                if status.ok {
                    snapshot.statusFields = status.fields
                    snapshot.statusError = nil
                } else {
                    snapshot.statusError = status.category
                }
            }
            if let readiness {
                snapshot.readinessFields = readiness.fields
            }
            if previousPhase != .connected {
                activityToAdd = ActivityEntry(
                    timestamp: nowDate,
                    operation: "Connection",
                    outcome: "PASS",
                    category: .ok,
                    detail: previousPhase == .connecting
                        ? "Authenticated heartbeat established."
                        : "Authenticated connection restored."
                )
            } else if previousError != nil {
                activityToAdd = ActivityEntry(
                    timestamp: nowDate,
                    operation: "Connection",
                    outcome: "PASS",
                    category: .ok,
                    detail: "Authenticated connection restored."
                )
            }
            monitor.refresh(atMs: nowMs)
            snapshot.phase = monitor.phase
        } else {
            monitor.recordFailure(heartbeat.category, atMs: nowMs)
            snapshot.phase = monitor.phase
            snapshot.lastAttemptAt = nowDate
            snapshot.lastError = heartbeat.category
            snapshot.statusError = nil
            if previousPhase == .connected || previousPhase == .connecting || previousError != heartbeat.category {
                activityToAdd = ActivityEntry(
                    timestamp: nowDate,
                    operation: "Heartbeat",
                    outcome: "FAIL",
                    category: heartbeat.category,
                    detail: heartbeat.category.title
                )
            }
        }
        snapshot.heartbeatIntervalMs = heartbeatIntervalMs
        snapshot.staleAfterMs = staleAfterMs
        if let entry = activityToAdd {
            appendActivityLocked(entry)
        }
        let copy = snapshot
        lock.unlock()
        emit(copy)
    }

    private func performDiagnostic(_ operation: BridgeOperation) {
        let result = client.call(operation)
        let nowDate = Date()
        let entry = ActivityEntry(
            timestamp: nowDate,
            operation: operation.title,
            outcome: result.ok ? "PASS" : "FAIL",
            category: result.category,
            detail: "\(result.category.title) · \(result.elapsedMs) ms"
        )
        lock.lock()
        if operation == .checkReadiness {
            snapshot.readinessFields = result.fields
        }
        snapshot.diagnosticOutput = DiagnosticOutput(
            operation: operation,
            result: result,
            timestamp: nowDate
        )
        appendActivityLocked(entry)
        let copy = snapshot
        lock.unlock()
        emit(copy)
    }

    private func performService(_ action: ServiceAction, service: ApprovedService) {
        let result = client.call(action.operation, argument: service.rawValue)
        let nowDate = Date()
        let entry = ActivityEntry(
            timestamp: nowDate,
            operation: "\(action.title) \(service.displayName)",
            outcome: result.ok ? "PASS" : "FAIL",
            category: result.category,
            detail: "\(result.category.title) · \(result.elapsedMs) ms"
        )
        lock.lock()
        snapshot.diagnosticOutput = DiagnosticOutput(
            operation: action.operation,
            result: result,
            timestamp: nowDate
        )
        appendActivityLocked(entry)
        let copy = snapshot
        lock.unlock()
        emit(copy)
    }

    private func appendActivityLocked(_ entry: ActivityEntry) {
        snapshot.activity.insert(entry, at: 0)
        if snapshot.activity.count > Self.maximumActivity {
            snapshot.activity.removeLast(snapshot.activity.count - Self.maximumActivity)
        }
    }

    private func emit(_ snapshot: ManagerSnapshot) {
        let callback = onUpdate
        DispatchQueue.main.async {
            callback?(snapshot)
        }
    }

    private func monotonicMilliseconds() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}

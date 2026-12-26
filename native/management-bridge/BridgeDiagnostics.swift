import Darwin
import Foundation

enum ApprovedApplications {
    static let fixedPingIdentifier = "com.aegis.messaging.fixed-ping-login.dev"
    static let fixedPingRecordedCDHash = "18ab3e0063c642b7a02989b93c4329cbe004cc9e"
}

struct BridgeConfiguration {
    let role: BridgeRole
    let localIdentity: AccountIdentity
    let peerIdentity: AccountIdentity
    let peerPin: String
    let socketPath: String
    let stateDirectory: String?
    let fixedPingStateDirectory: String
    let fixedPingAppPath: String
    let requestTimeoutMs: Int
    let serverReadTimeoutMs: Int
    let responseTimeoutMs: Int
    let requestMaxAgeMs: Int64
    let futureSkewMs: Int64
    let ledgerRetentionMs: Int64
    let heartbeatIntervalMs: Int
    let staleAfterMs: Int64
    let serverMaxWorkers: Int

    init(
        role: BridgeRole,
        localIdentity: AccountIdentity,
        peerIdentity: AccountIdentity,
        peerPin: String,
        socketPath: String,
        stateDirectory: String? = nil,
        fixedPingStateDirectory: String = "/Users/AEGISaegis/Library/AEGIS Ping Bridge",
        fixedPingAppPath: String = "/Applications/AEGIS Fixed Ping.app",
        requestTimeoutMs: Int = 2_000,
        serverReadTimeoutMs: Int = 2_000,
        responseTimeoutMs: Int = 2_000,
        requestMaxAgeMs: Int64 = 30_000,
        futureSkewMs: Int64 = 5_000,
        ledgerRetentionMs: Int64 = 60_000,
        heartbeatIntervalMs: Int = 2_000,
        staleAfterMs: Int64 = 6_000,
        serverMaxWorkers: Int = 4
    ) {
        self.role = role
        self.localIdentity = localIdentity
        self.peerIdentity = peerIdentity
        self.peerPin = peerPin
        self.socketPath = socketPath
        self.stateDirectory = stateDirectory
        self.fixedPingStateDirectory = fixedPingStateDirectory
        self.fixedPingAppPath = fixedPingAppPath
        self.requestTimeoutMs = max(1, requestTimeoutMs)
        self.serverReadTimeoutMs = max(1, serverReadTimeoutMs)
        self.responseTimeoutMs = max(1, responseTimeoutMs)
        self.requestMaxAgeMs = max(1, requestMaxAgeMs)
        self.futureSkewMs = max(0, futureSkewMs)
        self.ledgerRetentionMs = max(1, ledgerRetentionMs)
        self.heartbeatIntervalMs = max(1, heartbeatIntervalMs)
        self.staleAfterMs = max(1, staleAfterMs)
        self.serverMaxWorkers = max(1, serverMaxWorkers)
    }

    var socketDirectoryPath: String {
        (socketPath as NSString).deletingLastPathComponent
    }
}

extension BridgeConfiguration {
    static let productionSocketPath = "/private/tmp/com.aegis.bridge.502/bridge.sock"
    static let productionStateDirectoryRelativePath = "Library/AEGIS Management Bridge"

    static func productionStateDirectory(for identity: AccountIdentity) -> String {
        identity.homeDirectory + "/" + productionStateDirectoryRelativePath
    }

    static func productionAgent(pin: String) -> BridgeConfiguration {
        let identity = BridgeAccountPolicy.agent
        return BridgeConfiguration(
            role: .agent,
            localIdentity: identity,
            peerIdentity: BridgeAccountPolicy.manager,
            peerPin: pin,
            socketPath: productionSocketPath,
            stateDirectory: productionStateDirectory(for: identity),
            fixedPingStateDirectory: identity.homeDirectory + "/Library/AEGIS Ping Bridge",
            fixedPingAppPath: "/Applications/AEGIS Fixed Ping.app"
        )
    }

    static func productionManager(pin: String) -> BridgeConfiguration {
        BridgeConfiguration(
            role: .manager,
            localIdentity: BridgeAccountPolicy.manager,
            peerIdentity: BridgeAccountPolicy.agent,
            peerPin: pin,
            socketPath: productionSocketPath,
            stateDirectory: nil
        )
    }
}

final class BridgeDiagnostics {
    let configuration: BridgeConfiguration
    let stateStore: BridgeStateStore
    let services: ServiceControlling
    let presence: PresenceProviding
    private let socketIsActive: () -> Bool
    private let startedAt: DispatchTime

    init(
        configuration: BridgeConfiguration,
        stateStore: BridgeStateStore,
        services: ServiceControlling,
        presence: PresenceProviding,
        socketIsActive: @escaping () -> Bool
    ) {
        self.configuration = configuration
        self.stateStore = stateStore
        self.services = services
        self.presence = presence
        self.socketIsActive = socketIsActive
        self.startedAt = DispatchTime.now()
    }

    var uptimeSeconds: Int {
        let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds
        return max(0, Int(elapsed / 1_000_000_000))
    }

    private var liveControlsValue: String {
        services.controllerKind == "locked" ? "disabled" : "mock_only"
    }

    private func localIdentityValid() -> Bool {
        BridgeAccountPolicy.currentMatches(configuration.localIdentity)
    }

    private func selfSignatureValid() -> Bool {
        (try? CodeSignatureIdentity.verifySelf(expectedHash: configuration.peerPin)) != nil
    }

    private func fixedPingListener() -> ListenerProbeResult {
        ListenerInspector(
            stateDirectory: configuration.fixedPingStateDirectory,
            expectedOwner: configuration.localIdentity.uid
        ).inspectFixedPing()
    }

    private func serviceStateFromListener(_ probe: ListenerProbeResult) -> String {
        switch probe {
        case .lockHeld: return "listener_lock_held"
        case .notDetected: return "not_observed"
        case .unavailable: return "unavailable"
        }
    }

    private struct LiveChecks {
        let identity: Bool
        let signature: Bool
        let stateDirectory: Bool
        let replayLedger: Bool
        let listener: Bool
        let servicePlane: Bool

        var ready: Bool {
            identity && signature && stateDirectory && replayLedger && listener && servicePlane
        }
    }

    private func liveChecks() -> LiveChecks {
        LiveChecks(
            identity: localIdentityValid(),
            signature: selfSignatureValid(),
            stateDirectory: stateStore.directoryHealthy(),
            replayLedger: stateStore.healthCheck(),
            listener: socketIsActive(),
            servicePlane: services.health()
        )
    }

    private func checkFields(_ checks: [(String, Bool)]) -> [String: String] {
        var fields: [String: String] = [:]
        for (key, passed) in checks {
            fields[key] = passed ? "pass" : "fail"
        }
        return fields
    }

    func execute(_ request: BridgeRequest, peerVerified: Bool = true) -> BridgeResponse {
        let id = request.requestID
        switch request.operation {
        case .heartbeat:
            return .success(requestID: id, fields: [
                "state": "serving",
                "uptime_s": String(uptimeSeconds),
            ])

        case .status:
            let snapshot = presence.snapshot()
            let listener = fixedPingListener()
            let checks = liveChecks()
            return .success(requestID: id, fields: [
                "bridge_version": "2.7",
                "uptime_s": String(uptimeSeconds),
                "agent_uid": String(configuration.localIdentity.uid),
                "agent_account": configuration.localIdentity.accountName,
                "manager_uid": String(configuration.peerIdentity.uid),
                "manager_account": configuration.peerIdentity.accountName,
                "identity": checks.identity && peerVerified ? "verified" : "unverified",
                "peer_signature": peerVerified ? "verified" : "invalid",
                "local_signature": checks.signature ? "verified" : "invalid",
                "presence_freebuff": snapshot.freebuff.rawValue,
                "presence_fixed_ping": snapshot.fixedPing.rawValue,
                "presence_conversation_pilot": snapshot.conversationPilot.rawValue,
                "presence_note": "presence_only_not_authorization",
                "listener_bridge": checks.listener ? "verified" : "unavailable",
                "listener_fixed_ping": listener.rawValue,
                "listener_conversation_pilot": "unavailable",
                "service_fixed_ping": serviceStateFromListener(listener),
                "service_conversation_pilot": "unavailable",
                "live_service_controls": liveControlsValue,
                "login_startup": "prepared_not_registered",
                "replay_ledger": checks.replayLedger ? "ok" : "unavailable",
                "ready_level": checks.ready ? "ready" : "not_ready",
            ])

        case .verifyIdentity:
            guard localIdentityValid() else {
                return .failure(requestID: id, code: .wrongAccount, fields: [
                    "agent_identity": "unverified",
                    "agent_uid": String(configuration.localIdentity.uid),
                    "agent_account": configuration.localIdentity.accountName,
                ])
            }
            guard selfSignatureValid() else {
                return .failure(requestID: id, code: .signatureInvalid, fields: [
                    "local_signature": "invalid",
                ])
            }
            guard peerVerified else {
                return .failure(requestID: id, code: .authenticationFailed, fields: [
                    "manager_identity": "unverified",
                ])
            }
            return .success(requestID: id, fields: [
                "agent_uid": String(configuration.localIdentity.uid),
                "agent_account": configuration.localIdentity.accountName,
                "agent_identity": "verified",
                "agent_home_match": "verified",
                "manager_uid": String(configuration.peerIdentity.uid),
                "manager_account": configuration.peerIdentity.accountName,
                "manager_identity": "verified",
                "manager_signature": "verified",
                "local_signature": "verified",
            ])

        case .selfTest:
            let live = liveChecks()
            let checks: [(String, String, Bool)] = [
                ("check_identity", "account_identity", live.identity),
                ("check_signature", "code_signature", live.signature),
                ("check_state", "state_directory", live.stateDirectory),
                ("check_ledger", "replay_ledger", live.replayLedger),
                ("check_listener", "listener_socket", live.listener),
                ("check_service", "service_plane", live.servicePlane),
            ]
            let passed = checks.filter { $0.2 }.count
            var fields: [String: String] = [
                "checks": String(checks.count),
                "passed": String(passed),
                "failed": String(checks.count - passed),
                "result": passed == checks.count ? "PASS" : "FAIL",
            ]
            for (key, _, value) in checks {
                fields[key] = value ? "pass" : "fail"
            }
            return live.ready
                ? .success(requestID: id, fields: fields)
                : .failure(requestID: id, code: .notReady, fields: fields)

        case .verifySignatures:
            guard selfSignatureValid() else {
                return .failure(requestID: id, code: .signatureInvalid, fields: [
                    "self_signature": "invalid",
                ])
            }
            let status = CodeSignatureIdentity.inspectApp(
                path: configuration.fixedPingAppPath,
                expectedIdentifier: ApprovedApplications.fixedPingIdentifier,
                recordedCDHash: ApprovedApplications.fixedPingRecordedCDHash
            )
            let fields: [String: String] = [
                "self_signature": "verified",
                "self_cdhash": configuration.peerPin,
                "fixed_ping_signature": status.rawValue,
            ]
            if status == .invalid {
                return .failure(requestID: id, code: .signatureInvalid, fields: fields)
            }
            return .success(requestID: id, fields: fields)

        case .inspectListeners:
            let listener = fixedPingListener()
            let bridgeOK = socketIsActive()
            let fields: [String: String] = [
                "bridge_listener": bridgeOK ? "verified" : "unavailable",
                "fixed_ping_listener": listener.rawValue,
                "fixed_ping_note": "lock_probe_only_not_messages_health",
                "conversation_pilot_listener": "unavailable",
                "conversation_pilot_note": "no_verified_probe",
                "live_controls": liveControlsValue,
            ]
            return bridgeOK
                ? .success(requestID: id, fields: fields)
                : .failure(requestID: id, code: .listenerUnavailable, fields: fields)

        case .checkReadiness:
            let live = liveChecks()
            let checks: [(String, Bool)] = [
                ("check_identity", live.identity),
                ("check_signature", live.signature),
                ("check_state", live.stateDirectory),
                ("check_replay", live.replayLedger),
                ("check_listener", live.listener),
                ("check_service_plane", live.servicePlane),
            ]
            let ready = live.ready
            let listener = fixedPingListener()
            var fields = checkFields(checks)
            fields["level"] = ready ? "ready" : "not_ready"
            fields["live_controls"] = liveControlsValue
            fields["login_startup"] = "prepared_not_registered"
            fields["listener_fixed_ping"] = listener.rawValue
            fields["service_conversation_pilot"] = "unavailable"
            return ready
                ? .success(requestID: id, fields: fields)
                : .failure(requestID: id, code: .notReady, fields: fields)

        case .diagnosticSummary:
            let snapshot = presence.snapshot()
            let listener = fixedPingListener()
            let checks = liveChecks()
            let fields: [String: String] = [
                "summary": "agent_serving",
                "uptime_s": String(uptimeSeconds),
                "identity": checks.identity ? "verified" : "unverified",
                "signature": checks.signature ? "verified" : "invalid",
                "presence": snapshot.summary,
                "presence_note": "presence_only_not_authorization",
                "listener_bridge": checks.listener ? "verified" : "unavailable",
                "listener_fixed_ping": listener.rawValue,
                "listener_conversation_pilot": "unavailable",
                "readiness": checks.ready ? "ready" : "not_ready",
                "live_controls": liveControlsValue,
                "login_startup": "prepared_not_registered",
                "replay_ledger": checks.replayLedger ? "ok" : "unavailable",
            ]
            return checks.ready
                ? .success(requestID: id, fields: fields)
                : .failure(requestID: id, code: .notReady, fields: fields)

        case .serviceStart, .serviceStop, .serviceRestart:
            guard let action = request.operation.serviceAction,
                  let service = ApprovedService(rawValue: request.argument) else {
                return .failure(requestID: id, code: .invalidRequest)
            }
            let result = services.perform(action, on: service)
            let fields: [String: String] = [
                "service": service.rawValue,
                "action": action.rawValue,
                "state": result.state,
                "changed": result.changed ? "yes" : "no",
                "controller": result.controller,
                "live_controls": liveControlsValue,
            ]
            return result.success
                ? .success(requestID: id, fields: fields)
                : .failure(requestID: id, code: result.category, fields: fields)
        }
    }
}

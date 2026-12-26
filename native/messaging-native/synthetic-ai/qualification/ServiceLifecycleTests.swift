import CryptoKit
import Darwin
import Foundation

// Offline checks for Phase 5.2 persistent service engineering. Temporary files
// only. No listener, LaunchAgent install, permission, trust, keychain or live
// network state is changed.
enum ServiceLifecycleTests {
    private enum Failure: Error { case failed(String) }

    private static func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw Failure.failed(name) }
        print("PASS: \(name)")
    }

    private static func makePrivateDirectory(_ parent: URL, _ name: String,
                                             mode: mode_t = 0o700) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: mode)])
        guard chmod(url.path, mode) == 0 else { throw Failure.failed("chmod directory") }
        return url
    }

    private static func healthReport(state: ServiceLifecycleState = .ready,
                                     reason: String = "none",
                                     capabilities: [ServiceCapabilityHealth]? = nil,
                                     refresh: ServiceRefreshStatus = ServiceRefreshStatus())
        -> ServiceHealthReport {
        let updatedAt = ISO8601DateFormatter.service.string(from: Date())
        let caps = capabilities ?? ServiceActivationPolicy.all(environment: [:],
            probe: { _ in false })
        return ServiceHealthReport(state: state, reason: reason, updatedAt: updatedAt,
            launchAttempt: 1, listenerLock: "held", capabilities: caps, refresh: refresh)
    }

    static func run() throws {
        try lifecycleChecks()
        try recoveryChecks()
        try healthChecks()
        try activationChecks()
        try launchAgentChecks()
        try startupGateChecks()
        try managementChecks()
        try pinConfigurationChecks()
        try resourceCleanupChecks()
        try managementConnectionChecks()
    }

    private static func bindTempSocket(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return -1
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() {
                buffer[index] = UInt8(bitPattern: byte)
            }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bound != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    private static func manifestData(privateKey: Curve25519.Signing.PrivateKey,
                                     generation: Int,
                                     pins: [String],
                                     allowedUID: Int = 501) throws -> Data {
        let payload = ServiceManagementPinConfiguration.canonicalPayload(
            allowedClientUID: uid_t(allowedUID), generation: generation, pins: pins)
        let signature = try privateKey.signature(for: Data(payload.utf8))
        let object: [String: Any] = [
            "version": 1,
            "allowedClientUID": allowedUID,
            "generation": generation,
            "approvedClientPins": pins,
            "signature": signature.base64EncodedString(),
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func writePrivateFile(_ data: Data, to path: String,
                                         mode: mode_t = 0o600) throws {
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        guard chmod(path, mode) == 0 else { throw Failure.failed("chmod private file") }
    }

    private static func lifecycleChecks() throws {
        var events: [ServiceLifecycleEvent] = []
        let lifecycle = ServiceLifecycle { events.append($0) }
        try check(lifecycle.state == .starting && !lifecycle.isTerminal,
                  "service starts in starting state")
        try check(!lifecycle.finishShutdown(), "shutdown cannot finish before it starts")
        try check(lifecycle.markReady() && lifecycle.state == .ready,
                  "starting service becomes ready")
        try check(!lifecycle.markReady(), "ready service cannot become ready twice")
        try check(lifecycle.beginShutdown() && lifecycle.state == .stopping,
                  "ready service begins graceful shutdown")
        try check(!lifecycle.beginShutdown(), "shutdown cannot start twice")
        try check(lifecycle.finishShutdown() && lifecycle.state == .stopped &&
                  lifecycle.isTerminal, "stopping service becomes stopped")
        try check(!lifecycle.beginShutdown() && !lifecycle.refuse(reason: .wrongAccount),
                  "terminal service refuses further transitions")
        try check(events.map(\.state) == [.ready, .stopping, .stopped],
                  "lifecycle emits each state change once")

        let refused = ServiceLifecycle()
        try check(refused.refuse(reason: .signatureInvalid) &&
                  refused.state == .refused && refused.reason == "signature_invalid",
                  "startup refusal records a fixed reason")
        let crashLoop = ServiceLifecycle()
        try check(crashLoop.stopCrashLoop() &&
                  crashLoop.state == .crashLoopStopped && crashLoop.reason == "crash_loop",
                  "crash loop stop is a distinct terminal state")
    }

    private static func recoveryChecks() throws {
        let policy = ServiceRecoveryPolicy.standard
        try check(ServiceRecovery.backoffMilliseconds(attempt: 1, policy: policy) == 0,
                  "first launch has no restart backoff")
        try check(ServiceRecovery.backoffMilliseconds(attempt: 2, policy: policy) == 1_000,
                  "second launch waits the base backoff")
        try check(ServiceRecovery.backoffMilliseconds(attempt: 3, policy: policy) == 2_000,
                  "restart backoff doubles")
        try check(ServiceRecovery.backoffMilliseconds(attempt: 99, policy: policy) == 30_000,
                  "restart backoff is capped")

        var state = ServiceRecoveryState()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for attempt in 1...5 {
            let outcome = ServiceRecovery.recordLaunch(state: &state,
                at: base.addingTimeInterval(Double(attempt) * 2), policy: policy)
            try check(outcome == .start(attempt: attempt,
                backoffMilliseconds: ServiceRecovery.backoffMilliseconds(attempt: attempt,
                    policy: policy)), "launch \(attempt) is allowed with backoff")
        }
        let stopped = ServiceRecovery.recordLaunch(state: &state,
            at: base.addingTimeInterval(12), policy: policy)
        try check(stopped == .crashLoopStopped && state.launches.count == 5,
                  "sixth launch inside the window stops the crash loop")

        // After the window passes, old launches do not count against the budget.
        let later = base.addingTimeInterval(2_000)
        let afterWindow = ServiceRecovery.recordLaunch(state: &state, at: later, policy: policy)
        try check(afterWindow == .start(attempt: 1, backoffMilliseconds: 0) &&
                  state.launches.count == 1,
                  "old launch records expire from the crash window")
        ServiceRecovery.reset(state: &state)
        try check(state.launches.isEmpty, "graceful stop resets the crash budget")

        // Recovery state file validation.
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aegis-service-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: root) }
        let support = try makePrivateDirectory(root, "support")
        let recoveryPath = support.appendingPathComponent("crash-recovery.json").path
        try check(try ServiceRecoveryStore.load(from: recoveryPath) == nil,
                  "missing recovery state is a fresh start")
        var saved = ServiceRecoveryState(launches: [1_800_000_000, 1_800_000_001])
        try ServiceRecoveryStore.save(saved, to: recoveryPath)
        saved = try ServiceRecoveryStore.load(from: recoveryPath) ?? ServiceRecoveryState()
        try check(saved.launches.count == 2, "recovery state round trips")
        try Data("{\"version\":1,\"launches\":[\"bad\"]}".utf8)
            .write(to: URL(fileURLWithPath: recoveryPath), options: .atomic)
        do {
            _ = try ServiceRecoveryStore.load(from: recoveryPath)
            try check(false, "malformed recovery state is refused")
        } catch ServiceRecoveryStoreError.malformed {
            try check(true, "malformed recovery state is refused")
        }
    }

    private static func healthChecks() throws {
        let report = healthReport(refresh: ServiceRefreshStatus(
            status: "current", lastSuccessAt: "2026-12-16T15:00:00.000Z",
            lastObservedAt: "2026-12-16T15:00:00.000Z", failureCount: 2))
        guard let encoded = report.encoded() else {
            try check(false, "valid health report encodes")
            return
        }
        try check(encoded.count <= ServiceHealthStore.maxBytes,
                  "health report stays bounded")
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        try check(object?["label"] as? String == ServicePaths.label &&
                  object?["identifier"] as? String == ServicePaths.identifier &&
                  object?["version"] as? Int == 1,
                  "health report carries fixed identity fields")
        try check((object?["capabilities"] as? [String])?.allSatisfy { $0.contains("=") } == true,
                  "health report lists fixed capability states")

        var invalid = report
        invalid.reason = "not a safe token"
        try check(invalid.encoded() == nil, "health report rejects unsafe tokens")

        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aegis-health-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: root) }
        let support = try makePrivateDirectory(root, "support")
        let healthPath = support.appendingPathComponent("health.json").path
        try ServiceHealthStore.write(report, to: healthPath)
        var info = stat()
        try check(lstat(healthPath, &info) == 0 &&
                  info.st_mode & 0o7777 == 0o600 &&
                  info.st_uid == geteuid(),
                  "health file is owner-only")
        let loaded = try ServiceHealthStore.read(from: healthPath)
        try check(loaded.report == report, "health report round trips atomically")
        let past = Date().addingTimeInterval(-31)
        try check(ServiceHealthStore.isStale(past, now: Date()),
                  "old health report is stale")
        try check(!ServiceHealthStore.isStale(Date(), now: Date()),
                  "fresh health report is current")

        // Unsafe directory and symlinked health file are refused.
        let writable = try makePrivateDirectory(root, "writable", mode: 0o777)
        do {
            try ServiceHealthStore.write(report,
                to: writable.appendingPathComponent("health.json").path)
            try check(false, "writable support directory is refused")
        } catch ServiceHealthStoreError.unsafeDirectory {
            try check(true, "writable support directory is refused")
        }
        let link = support.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link,
            withDestinationURL: URL(fileURLWithPath: healthPath))
        do {
            _ = try ServiceHealthStore.read(from: link.path)
            try check(false, "symlinked health file is refused")
        } catch ServiceHealthStoreError.unsafeFile {
            try check(true, "symlinked health file is refused")
        }
        try Data("{bad".utf8).write(to: URL(fileURLWithPath: healthPath), options: .atomic)
        do {
            _ = try ServiceHealthStore.read(from: healthPath)
            try check(false, "malformed health file is refused")
        } catch ServiceHealthStoreError.malformed {
            try check(true, "malformed health file is refused")
        }
    }

    private static func activationChecks() throws {
        let crimson = ServiceCapabilities.descriptor(for: .crimsonSnapshot)
        let flag = [crimson.enableVariable: "1"]
        try check(ServiceActivationPolicy.rejectedActivation(flag) == .crimsonSnapshot,
                  "unapproved capability activation is detected")
        try check(ServiceActivationPolicy.rejectedActivation([:]) == nil,
                  "empty environment has no activation attempt")
        try check(ServiceActivationPolicy.rejectedActivation(
                    [crimson.enableVariable: "true"]) == nil,
                  "non-exact activation value is not an activation attempt")

        let denied = ServiceActivationPolicy.capability(.crimsonSnapshot,
            environment: flag, killSwitchPath: "/none", probe: { _ in false })
        try check(denied.state == .notApproved,
                  "environment flag cannot enable an unapproved permanent capability")
        let off = ServiceActivationPolicy.capability(.crimsonSnapshot,
            environment: [:], killSwitchPath: "/none", probe: { _ in false })
        try check(off.state == .disabledByDefault,
                  "unapproved permanent capability stays disabled by default")
        let killed = ServiceActivationPolicy.capability(.crimsonSnapshot,
            environment: flag, killSwitchPath: "/none", probe: { _ in true })
        try check(killed.state == .notApproved,
                  "unapproved capability never reports enabled even with a clear switch")

        // Existing Phase 5 behavior without an approval list is unchanged.
        let existing = ServiceHealth.capability(.crimsonSnapshot,
            configuration: ServiceRuntimeConfiguration(environment: flag),
            killSwitchPath: "/none", probe: { _ in false })
        try check(existing.state == .enabled,
                  "existing capability check without an allowlist stays unchanged")
        let all = ServiceActivationPolicy.all(environment: [
            crimson.enableVariable: "1", "AEGIS_LOCAL_INFERENCE": "1",
        ], probe: { _ in false })
        try check(all.allSatisfy { $0.state == .notApproved || $0.state == .unimplemented },
                  "permanent service reports no enabled capability")
        try check(all.first(where: { $0.id == .crimsonSnapshot })?.state == .notApproved &&
                  all.first(where: { $0.id == .localInference })?.state == .unimplemented,
                  "permanent capability states are distinct and fail closed")
    }

    private static func launchAgentChecks() throws {
        let plist = ServiceLaunchAgent.propertyList()
        try check(ServiceLaunchAgent.validate(plist).isEmpty,
                  "LaunchAgent configuration passes validation")
        try check(plist["Label"] as? String == ServicePaths.label &&
                  plist["ProgramArguments"] as? [String] == [ServicePaths.executable, "--service"],
                  "LaunchAgent uses the permanent label and controlled service mode")
        try check(plist["RunAtLoad"] as? Bool == false &&
                  (plist["KeepAlive"] as? [String: Any])?["SuccessfulExit"] as? Bool == false &&
                  (plist["KeepAlive"] as? [String: Any])?["AfterInitialDemand"] as? Bool == true,
                  "LaunchAgent defers keep-alive until demand and restarts only abnormal exits")
        try check((plist["EnvironmentVariables"] as? [String: String])?.keys.sorted() == ["PATH"],
                  "LaunchAgent environment has no capability switch")
        guard let data = try? ServiceLaunchAgent.plistData(),
              let parsed = try PropertyListSerialization.propertyList(from: data, options: [],
                                                                      format: nil) as? [String: Any] else {
            try check(false, "LaunchAgent plist serializes")
            return
        }
        try check(parsed["Label"] as? String == ServicePaths.label,
                  "LaunchAgent plist round trips")

        func invalid(_ mutate: (inout [String: Any]) -> Void, _ expected: ServiceLaunchAgent.ValidationError,
                     _ name: String) throws {
            var copy = plist
            mutate(&copy)
            try check(ServiceLaunchAgent.validate(copy).contains(expected), name)
        }
        try invalid({ $0["Label"] = "com.aegis.other" }, .wrongLabel,
                    "LaunchAgent refuses a different label")
        try invalid({ $0["ProgramArguments"] = [ServicePaths.executable, "--enable-conversation"] },
                    .wrongProgram, "LaunchAgent refuses an enabling argument")
        try invalid({ $0["RunAtLoad"] = true }, .runAtLoadEnabled,
                    "LaunchAgent refuses automatic login start")
        try invalid({ $0["KeepAlive"] = true }, .keepAliveInvalid,
                    "LaunchAgent refuses unconditional KeepAlive")
        try invalid({ $0["KeepAlive"] = ["SuccessfulExit": false] },
                    .keepAliveInitialDemandMissing,
                    "LaunchAgent refuses SuccessfulExit without deferred initial demand")
        try invalid({ $0["KeepAlive"] = ["SuccessfulExit": false,
                    "AfterInitialDemand": false] }, .keepAliveInvalid,
                    "LaunchAgent refuses AfterInitialDemand=false")
        try invalid({ $0["KeepAlive"] = ["SuccessfulExit": false,
                    "AfterInitialDemand": true, "Crashed": true] }, .keepAliveInvalid,
                    "LaunchAgent refuses extra KeepAlive conditions")
        try invalid({ $0["ThrottleInterval"] = 1 }, .throttleTooLow,
                    "LaunchAgent refuses a short crash throttle")
        try invalid({ $0["EnvironmentVariables"] = ["PATH": ServiceLaunchAgent.allowedPath,
                    "AEGIS_CRIMSON_SNAPSHOT": "1"] }, .capabilityVariable,
                    "LaunchAgent refuses a Crimson capability variable")
        try invalid({ $0["EnvironmentVariables"] = ["PATH": ServiceLaunchAgent.allowedPath,
                    "DYLD_INSERT_LIBRARIES": "/tmp/x"] }, .unknownEnvironment,
                    "LaunchAgent refuses unknown environment variables")
        try invalid({ $0["Umask"] = 0o022 }, .unsafeUmask,
                    "LaunchAgent refuses a group-readable umask")
        try invalid({ $0["StandardOutPath"] = "/tmp/out.log" }, .unsafePath,
                    "LaunchAgent refuses a log path outside the home")
        try invalid({ $0["StartInterval"] = 30 }, .unknownKey,
                    "LaunchAgent refuses unknown keys")
        try check(ServiceLaunchAgent.validate(plist,
                    expectedExecutable: "/tmp/other").contains(.wrongProgram),
                  "LaunchAgent refuses a different executable path")
    }

    private static func startupGateChecks() throws {
        let validEnvironment = ["PATH": "/usr/bin:/bin"]
        func checkGate(uid: uid_t = 502, euid: uid_t = 502, user: String = "AEGISaegis",
                       home: String = "/Users/AEGISaegis",
                       executable: String = ServicePaths.executable,
                       environment: [String: String] = validEnvironment,
                       signature: Bool = true,
                       lock: ServiceLockResult = .acquired) -> ServiceStartupResult {
            ServiceStartupGate.check(uid: uid, euid: euid, userName: user,
                homeDirectory: home, executablePath: executable,
                environment: environment, verifySignature: { path in
                    signature && path == ServicePaths.executable
                }, acquireListenerLock: { lock })
        }
        try check(checkGate() == .allowed, "valid startup passes the gate")
        try check(checkGate(uid: 501) == .refused(.wrongAccount),
                  "startup refuses a different UID")
        try check(checkGate(euid: 501) == .refused(.wrongAccount),
                  "startup refuses a different effective UID")
        try check(checkGate(user: "exampleuser") == .refused(.wrongAccount),
                  "startup refuses a different account name")
        try check(checkGate(home: "/Users/exampleuser") == .refused(.wrongAccount),
                  "startup refuses a different home directory")
        try check(checkGate(executable: "/tmp/AEGISMessaging") == .refused(.wrongExecutable),
                  "startup refuses a different executable path")
        try check(checkGate(signature: false) == .refused(.signatureInvalid),
                  "startup refuses an invalid stable signature requirement")
        try check(checkGate(environment: ["AEGIS_CRIMSON_SNAPSHOT": "1"]) ==
                    .refused(.unapprovedCapability),
                  "startup refuses an unapproved capability activation")
        try check(checkGate(lock: .busy) == .refused(.listenerBusy),
                  "startup refuses a busy listener lock")
        try check(checkGate(lock: .unavailable) == .refused(.listenerLockUnavailable),
                  "startup refuses an unavailable listener lock")
        try check(ServicePaths.requirement.contains(ServicePaths.fingerprint) &&
                  ServicePaths.requirement.contains(ServicePaths.identifier),
                  "stable requirement pins the permanent identifier and fingerprint")
    }

    private static func managementChecks() throws {
        let defaultPolicy = ServiceManagementPolicy.standard
        try check(defaultPolicy.authorize(peerUID: 501, peerCDHash: nil) == .unconfigured,
                  "default management policy denies every unconfigured peer")
        let pin = String(repeating: "a", count: 40)
        try check(ServiceManagementPolicy.validPin(pin) &&
                  !ServiceManagementPolicy.validPin(String(repeating: "A", count: 40)) &&
                  !ServiceManagementPolicy.validPin("short"),
                  "management CDHash pin validation is exact")
        try check(defaultPolicy.authorize(peerUID: 501, peerCDHash: pin) == .unconfigured,
                  "default management policy has no approved client pin")
        let configured = ServiceManagementPolicy(allowedClientUID: 501,
                                                 approvedClientPins: [pin])
        try check(configured.authorize(peerUID: 501, peerCDHash: pin) == nil,
                  "configured management policy accepts the exact UID and pin")
        try check(configured.authorize(peerUID: 502, peerCDHash: pin) == .wrongAccount,
                  "management policy refuses a different UID")
        try check(configured.authorize(peerUID: 501,
                    peerCDHash: String(repeating: "b", count: 40)) == .unauthorizedPeer,
                  "management policy refuses a different CDHash")
        try check(configured.authorize(peerUID: 501, peerCDHash: nil) == .unauthorizedPeer,
                  "management policy requires a peer CDHash")
        let badPolicy = ServiceManagementPolicy(allowedClientUID: 501,
                                                approvedClientPins: ["bad"])
        try check(badPolicy.authorize(peerUID: 501, peerCDHash: pin) == .unconfigured,
                  "invalid configured pin denies everyone")

        try check(ServiceManagementCommand.allCases.map(\.rawValue) ==
                    ["status", "health", "capabilities"],
                  "management interface exposes only read-only commands")

        func parse(_ text: String) -> Result<ServiceManagementCommand, ServiceManagementDenial> {
            ServiceManagementProtocol.parse(Data(text.utf8))
        }
        try check((try? parse("{\"command\":\"status\"}").get()) == .status,
                  "management parses a status request")
        try check((try? parse("{\"command\":\"health\"}").get()) == .health,
                  "management parses a health request")
        try check((try? parse("{\"command\":\"capabilities\"}").get()) == .capabilities,
                  "management parses a capabilities request")
        try check((try? parse("{\"command\":\"shutdown\"}").get()) == nil,
                  "management refuses a mutation or unknown command")
        try check((try? parse("{\"command\":\"STATUS\"}").get()) == nil,
                  "management requires the exact command token")
        try check((try? parse("{\"command\":\"status\",\"path\":\"/tmp\"}").get()) == nil,
                  "management refuses extra request fields")
        try check((try? parse("[]").get()) == nil,
                  "management refuses a non-object request")
        try check((try? parse(String(repeating: "x", count: 300)).get()) == nil,
                  "management refuses an oversized request")
        if case .success = parse("") {
            try check(false, "management refuses an empty request")
        } else {
            try check(true, "management refuses an empty request")
        }

        // Disabled and unapproved capabilities are reported truthfully.
        let report = healthReport(capabilities: ServiceActivationPolicy.all(
            environment: ["AEGIS_CRIMSON_SNAPSHOT": "1"], probe: { _ in false }))
        let snapshot = ServiceStatusSnapshot(report: report)
        guard let statusData = ServiceManagementProtocol.response(command: .status,
                                                                  snapshot: snapshot),
              let healthData = ServiceManagementProtocol.response(command: .health,
                                                                  snapshot: snapshot),
              let capsData = ServiceManagementProtocol.response(command: .capabilities,
                                                                snapshot: snapshot) else {
            try check(false, "management responses encode")
            return
        }
        try check([statusData, healthData, capsData].allSatisfy {
                    $0.count <= ServiceManagementProtocol.maxResponseBytes
                  }, "management responses stay bounded")
        let status = try JSONSerialization.jsonObject(with: statusData) as? [String: Any]
        let health = try JSONSerialization.jsonObject(with: healthData) as? [String: Any]
        let caps = try JSONSerialization.jsonObject(with: capsData) as? [String: Any]
        try check(status?["state"] as? String == "ready" &&
                  status?["label"] as? String == ServicePaths.label &&
                  status?["refreshStatus"] as? String == "none",
                  "status response reports fixed service fields")
        try check((health?["capabilities"] as? [String])?.contains("crimson.snapshot=not_approved") == true,
                  "health response reports an unapproved capability as not approved")
        let items = caps?["capabilities"] as? [[String: Any]]
        try check(items?.first(where: { $0["id"] as? String == "crimson.snapshot" })?["state"] as? String ==
                    "not_approved" &&
                  items?.first(where: { $0["id"] as? String == "local.inference" })?["state"] as? String ==
                    "unimplemented",
                  "capabilities response reports each capability independently")
        for data in [statusData, healthData, capsData] {
            let text = String(decoding: data, as: UTF8.self)
            try check(!text.contains("/Users") && !text.contains("/tmp"),
                      "management response never includes file paths")
        }
        let denied = ServiceManagementProtocol.errorResponse(.unauthorizedPeer)
        let deniedObject = try JSONSerialization.jsonObject(with: denied) as? [String: Any]
        try check(deniedObject?["result"] as? String == "denied" &&
                  deniedObject?["reason"] as? String == "unauthorized_peer",
                  "management denial response has a fixed reason")
    }

    private static func pinConfigurationChecks() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aegis-pin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: root) }
        let support = try makePrivateDirectory(root, "support")
        let manifestPath = support.appendingPathComponent("approved-clients.json").path
        let owner = geteuid()
        let keyA = Curve25519.Signing.PrivateKey()
        let keyB = Curve25519.Signing.PrivateKey()
        let pubA = keyA.publicKey.rawRepresentation.base64EncodedString()
        let pubB = keyB.publicKey.rawRepresentation.base64EncodedString()
        let pinA = String(repeating: "a", count: 40)
        let pinB = String(repeating: "b", count: 40)

        try check(ServicePaths.approvedClientsPath ==
                    ServicePaths.supportDirectory + "/approved-clients.json",
                  "approved client manifest stays in the private support directory")
        try check(ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                    publicKeyBase64: pubA) == .absent,
                  "missing pin manifest keeps deny-all defaults")

        let gen1 = try manifestData(privateKey: keyA, generation: 1, pins: [pinA])
        try writePrivateFile(gen1, to: manifestPath)
        guard case .policy(let policyA, let generationA) =
                ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                    publicKeyBase64: pubA) else {
            try check(false, "valid signed pin manifest loads")
            return
        }
        try check(generationA == 1 && policyA.allowedClientUID == 501 &&
                  policyA.approvedClientPins == [pinA],
                  "valid signed pin manifest loads the approved client pin")
        try check(policyA.authorize(peerUID: 501, peerCDHash: pinA) == nil,
                  "signed pin manifest authorizes the exact UID and CDHash")
        try check(policyA.authorize(peerUID: 501, peerCDHash: pinB) == .unauthorizedPeer,
                  "signed pin manifest refuses a different client CDHash")
        try check(policyA.authorize(peerUID: 502, peerCDHash: pinA) == .wrongAccount,
                  "signed pin manifest refuses a different peer UID")
        try check(policyA.authorize(peerUID: 501, peerCDHash: nil) == .unauthorizedPeer,
                  "signed pin manifest requires a peer CDHash")
        try check(ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                    publicKeyBase64: pubB) == .invalid,
                  "pin manifest signed by an unapproved key is refused")
        try check(ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                    publicKeyBase64: "") == .invalid,
                  "empty pin public key refuses the manifest")
        try check(ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                    publicKeyBase64: "not-base64") == .invalid,
                  "invalid pin public key refuses the manifest")
        try check(ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                    publicKeyBase64: pubA, expectedOwner: owner + 1) == .invalid,
                  "pin manifest with a different owner is refused")

        func mutated(_ data: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
            guard var object = try JSONSerialization.jsonObject(with: data)
                    as? [String: Any] else {
                throw Failure.failed("manifest is a JSON object")
            }
            change(&object)
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }
        func expectInvalid(_ data: Data, key: String = pubA,
                           _ name: String) throws {
            try writePrivateFile(data, to: manifestPath)
            try check(ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                        publicKeyBase64: key) == .invalid, name)
        }

        try expectInvalid(try mutated(gen1) { $0["approvedClientPins"] = [pinB] },
                          "tampered pin list without a new signature is refused")
        try expectInvalid(try mutated(gen1) { $0["generation"] = 2 },
                          "tampered generation without a new signature is refused")
        try expectInvalid(try mutated(gen1) { $0["version"] = 2 },
                          "unsupported pin manifest version is refused")
        try expectInvalid(try mutated(gen1) { $0["extra"] = "field" },
                          "pin manifest with an unknown field is refused")
        try expectInvalid(try mutated(gen1) { $0["approvedClientPins"] = [] },
                          "pin manifest with no approved clients is refused")
        try expectInvalid(try mutated(gen1) { $0["approvedClientPins"] = [pinA.uppercased()] },
                          "pin manifest with an uppercase CDHash is refused")
        try expectInvalid(try mutated(gen1) { $0["signature"] = "not-base64" },
                          "pin manifest with a malformed signature is refused")
        try expectInvalid(try manifestData(privateKey: keyA, generation: 1,
                                            pins: [pinB, pinA]),
                          "pin manifest with unsorted pins is refused")
        try expectInvalid(try manifestData(privateKey: keyA, generation: 1,
                                            pins: [pinA, pinA]),
                          "pin manifest with duplicate pins is refused")
        let manyPins = (1...9).map { String(repeating: String($0), count: 40) }
        try expectInvalid(try manifestData(privateKey: keyA, generation: 1,
                                            pins: manyPins),
                          "pin manifest with too many pins is refused")
        try expectInvalid(try manifestData(privateKey: keyB, generation: 1,
                                            pins: [pinA]),
                          "pin manifest signature from another key is refused")
        try expectInvalid(Data(repeating: 0x20,
            count: ServiceManagementPinConfiguration.maxBytes + 1),
                          "oversized pin manifest is refused")
        try writePrivateFile(gen1, to: manifestPath, mode: 0o644)
        try check(ServiceManagementPinConfiguration.load(manifestPath: manifestPath,
                    publicKeyBase64: pubA) == .invalid,
                  "group-readable pin manifest is refused")
        try writePrivateFile(gen1, to: manifestPath)
        let linkPath = support.appendingPathComponent("pin-link.json").path
        try FileManager.default.createSymbolicLink(atPath: linkPath,
            withDestinationPath: manifestPath)
        try check(ServiceManagementPinConfiguration.load(manifestPath: linkPath,
                    publicKeyBase64: pubA) == .invalid,
                  "symlinked pin manifest is refused")

        // Pin rotation and rollback. A running service refuses a lower
        // generation; a restart accepts an operator rollback.
        let gen2 = try manifestData(privateKey: keyA, generation: 2, pins: [pinB])
        let evaluator = ServicePinPolicyEvaluator()
        let first = evaluator.evaluate(manifestPath: manifestPath, publicKeyBase64: pubA)
        try check(first.reason == nil && first.policy.approvedClientPins == [pinA] &&
                  first.policy.authorize(peerUID: 501, peerCDHash: pinA) == nil,
                  "evaluator loads the current signed pin generation")
        try writePrivateFile(gen2, to: manifestPath)
        let second = evaluator.evaluate(manifestPath: manifestPath, publicKeyBase64: pubA)
        try check(second.reason == nil && second.policy.approvedClientPins == [pinB] &&
                  second.policy.authorize(peerUID: 501, peerCDHash: pinB) == nil &&
                  second.policy.authorize(peerUID: 501, peerCDHash: pinA) == .unauthorizedPeer,
                  "pin rotation approves the new pin and retires the old pin")
        try writePrivateFile(gen1, to: manifestPath)
        let rollback = evaluator.evaluate(manifestPath: manifestPath, publicKeyBase64: pubA)
        try check(rollback.reason == "pin_generation_rollback" &&
                  rollback.policy.approvedClientPins.isEmpty &&
                  rollback.policy.authorize(peerUID: 501, peerCDHash: pinA) == .unconfigured,
                  "manifest rollback is refused while the service is running")
        let restarted = ServicePinPolicyEvaluator()
        let restored = restarted.evaluate(manifestPath: manifestPath, publicKeyBase64: pubA)
        try check(restored.reason == nil &&
                  restored.policy.approvedClientPins == [pinA] &&
                  restored.policy.authorize(peerUID: 501, peerCDHash: pinA) == nil,
                  "supervised rollback is accepted after a service restart")
        let tampered = try mutated(gen1) { $0["approvedClientPins"] = [pinB] }
        try writePrivateFile(tampered, to: manifestPath)
        let invalid = restarted.evaluate(manifestPath: manifestPath, publicKeyBase64: pubA)
        try check(invalid.reason == "pin_configuration_invalid" &&
                  invalid.policy.approvedClientPins.isEmpty &&
                  invalid.policy.authorize(peerUID: 501, peerCDHash: pinB) == .unconfigured,
                  "tampered manifest falls back to deny-all and reports the fixed reason")
        let absent = ServicePinPolicyEvaluator().evaluate(
            manifestPath: support.appendingPathComponent("missing.json").path,
            publicKeyBase64: pubA)
        try check(absent.reason == nil && absent.policy.approvedClientPins.isEmpty &&
                  absent.policy.authorize(peerUID: 501, peerCDHash: pinA) == .unconfigured,
                  "absent manifest keeps deny-all defaults")
    }

    private static func resourceCleanupChecks() throws {
        let caps = ServiceActivationPolicy.all(environment: [:], probe: { _ in false })
        try check(ServiceListenerLock.token(held: true) == "held" &&
                  ServiceListenerLock.token(held: false) == "none",
                  "health lock token follows actual ownership")

        // Successful shutdown reports stopped and no held listener lock.
        let stopped = ServiceHealthStore.cleanupReport(state: .stopped, reason: "none",
            lockHeld: false, capabilities: caps, launchAttempt: 3)
        try check(stopped.state == .stopped && stopped.listenerLock == "none",
                  "stopped health reports the listener lock released")
        guard let stoppedData = stopped.encoded(),
              let stoppedObject = try JSONSerialization.jsonObject(with: stoppedData)
                as? [String: Any] else {
            try check(false, "stopped health encodes")
            return
        }
        try check(stoppedObject["state"] as? String == "stopped" &&
                  stoppedObject["listenerLock"] as? String == "none",
                  "stopped health JSON never reports a held lock")

        // Failed startup and crash-loop stop report no lock and fixed reasons.
        let refused = ServiceHealthStore.cleanupReport(state: .refused,
            reason: "management_socket_unsafe", lockHeld: false,
            capabilities: caps, launchAttempt: 2)
        try check(refused.state == .refused && refused.listenerLock == "none" &&
                  refused.reason == "management_socket_unsafe",
                  "failed startup health reports no held lock")
        let crashLoop = ServiceHealthStore.cleanupReport(state: .crashLoopStopped,
            reason: "crash_loop", lockHeld: false, capabilities: caps, launchAttempt: 6)
        try check(crashLoop.listenerLock == "none" && crashLoop.state == .crashLoopStopped,
                  "crash-loop health reports no held lock")

        // Interrupted recovery: a persisted launch record makes the next start
        // attempt 2 with the base backoff, then a clean reset clears it.
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aegis-cleanup-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: root) }
        let support = try makePrivateDirectory(root, "support")
        let recoveryPath = support.appendingPathComponent("crash-recovery.json").path
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var state = ServiceRecoveryState()
        _ = ServiceRecovery.recordLaunch(state: &state, at: base, policy: .standard)
        try ServiceRecoveryStore.save(state, to: recoveryPath)
        var loaded = try ServiceRecoveryStore.load(from: recoveryPath) ?? ServiceRecoveryState()
        let interrupted = ServiceRecovery.recordLaunch(state: &loaded,
            at: base.addingTimeInterval(5), policy: .standard)
        try check(interrupted == .start(attempt: 2, backoffMilliseconds: 1_000),
                  "interrupted recovery resumes at attempt 2 with base backoff")
        ServiceRecovery.reset(state: &loaded)
        try ServiceRecoveryStore.save(loaded, to: recoveryPath)
        let reset = try ServiceRecoveryStore.load(from: recoveryPath) ?? ServiceRecoveryState()
        try check(reset.launches.isEmpty, "clean shutdown leaves an empty recovery ledger")

        // Resource cleanup removes only the bound socket identity.
        let socketPath = "/tmp/aegis-service-test-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(socketPath) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd >= 0 {
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            let bytes = Array(socketPath.utf8CString)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                for (index, byte) in bytes.enumerated() { buffer[index] = UInt8(bitPattern: byte) }
            }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            close(fd)
            if bound == 0 {
                var info = stat()
                try check(lstat(socketPath, &info) == 0, "test socket is bound")
                try check(!ServiceSocketCleanup.unlinkIfOwned(path: socketPath,
                    device: info.st_dev, inode: info.st_ino + 1),
                    "socket cleanup refuses a different inode")
                try check(lstat(socketPath, &info) == 0,
                          "replaced socket path is left untouched")
                try check(ServiceSocketCleanup.unlinkIfOwned(path: socketPath,
                    device: info.st_dev, inode: info.st_ino),
                    "socket cleanup removes the bound socket")
                try check(lstat(socketPath, &info) != 0,
                          "shutdown leaves no socket path")
            } else {
                try check(false, "test socket is bound")
            }
        } else {
            try check(false, "test socket can be created")
        }

        // Dedicated management socket boundary validation.
        try check(ServicePaths.socketDirectory == "/private/tmp/com.aegis.conversation.502" &&
                  ServicePaths.managementSocket == ServicePaths.socketDirectory + "/management.sock",
                  "management socket uses the dedicated boundary directory")
        try check(ServiceManagementBoundary.directoryACL == "user:exampleuser allow search" &&
                  ServiceManagementBoundary.socketACL == "user:exampleuser allow write",
                  "management ACL plan grants search and write only")
        let owner = geteuid()
        let boundary = try makePrivateDirectory(root, "boundary")
        try check(ServiceManagementBoundary.validateDirectory(boundary.path, owner: owner),
                  "private boundary directory passes validation")
        let unsafe = try makePrivateDirectory(root, "unsafe", mode: 0o755)
        try check(!ServiceManagementBoundary.validateDirectory(unsafe.path, owner: owner),
                  "group-readable boundary directory is refused")
        let created = root.appendingPathComponent("created-boundary").path
        try check(try ServiceManagementBoundary.ensureSocketDirectory(created, owner: owner) == created &&
                  ServiceManagementBoundary.validateDirectory(created, owner: owner),
                  "missing boundary directory is created owner-only")
        do {
            _ = try ServiceManagementBoundary.ensureSocketDirectory(unsafe.path, owner: owner)
            try check(false, "unsafe existing boundary directory is refused")
        } catch ServiceManagementBoundary.BoundaryError.unsafeDirectory {
            try check(true, "unsafe existing boundary directory is refused")
        }

        // Exact ACL test on a temporary directory and bound socket only. The
        // short /tmp path stays inside the Unix socket path limit. UID 501 gets
        // search on the directory and write on the socket, with no other rights.
        let aclRoot = URL(fileURLWithPath: "/tmp/aegis-acl-\(UUID().uuidString.prefix(8))",
                          isDirectory: true)
        try FileManager.default.createDirectory(at: aclRoot,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: aclRoot) }
        try check(chmod(aclRoot.path, 0o700) == 0, "short ACL boundary is owner-only")
        let socketLike = aclRoot.appendingPathComponent("s").path
        let aclFD = bindTempSocket(socketLike)
        try check(aclFD >= 0, "temporary ACL socket binds")
        if aclFD >= 0 { close(aclFD) }
        try check(chmod(socketLike, 0o600) == 0, "temporary ACL socket is owner-only")
        try check(ServiceManagementBoundary.validateSocket(socketLike, owner: owner),
                  "boundary socket validation accepts the temporary socket")
        try check(ServiceManagementBoundary.applyManagerAccess(
                    directory: aclRoot.path, socket: socketLike, viewerUID: 501),
                  "single-entry manager ACL applies to temporary boundary paths")
        func aclListing(_ path: String) -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/ls")
            process.arguments = ["-lde", path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self)
        }
        let directoryACL = aclListing(aclRoot.path)
        let socketACL = aclListing(socketLike)
        try check(directoryACL.contains("user:exampleuser allow search") &&
                  !directoryACL.contains("allow read") &&
                  !directoryACL.contains("allow list") &&
                  !directoryACL.contains("allow write"),
                  "directory ACL grants search only")
        try check(socketACL.contains("user:exampleuser allow write") &&
                  !socketACL.contains("allow read") &&
                  !socketACL.contains("allow search"),
                  "socket ACL grants write only")
        try check(!ServiceManagementBoundary.applyManagerAccess(
                    directory: aclRoot.path, socket: socketLike, viewerUID: 0),
                  "ACL helper refuses root viewer UID")

        // The ACL helper never follows a symlinked socket path.
        let aclTarget = aclRoot.appendingPathComponent("t").path
        try writePrivateFile(Data(), to: aclTarget)
        let aclLink = aclRoot.appendingPathComponent("l").path
        try FileManager.default.createSymbolicLink(atPath: aclLink,
            withDestinationPath: aclTarget)
        try check(!ServiceManagementBoundary.applyManagerAccess(
                    directory: aclRoot.path, socket: aclLink, viewerUID: 501),
                  "ACL helper refuses a symlinked socket path")
        try check(!aclListing(aclTarget).contains("user:exampleuser"),
                  "symlinked ACL target is not modified")

        // Directory substitutions: symlinks and wrong types are refused.
        let dirLink = root.appendingPathComponent("boundary-link").path
        try FileManager.default.createSymbolicLink(atPath: dirLink,
            withDestinationPath: boundary.path)
        do {
            _ = try ServiceManagementBoundary.ensureSocketDirectory(dirLink, owner: owner)
            try check(false, "symlinked boundary directory is refused")
        } catch ServiceManagementBoundary.BoundaryError.unsafeDirectory {
            try check(true, "symlinked boundary directory is refused")
        }
        let regularBoundary = root.appendingPathComponent("regular-boundary").path
        try writePrivateFile(Data(), to: regularBoundary)
        do {
            _ = try ServiceManagementBoundary.ensureSocketDirectory(regularBoundary, owner: owner)
            try check(false, "regular file at boundary directory is refused")
        } catch ServiceManagementBoundary.BoundaryError.unsafeDirectory {
            try check(true, "regular file at boundary directory is refused")
        }

        // Stale socket handling removes only an owned owner-only socket.
        let staleDir = URL(fileURLWithPath: "/tmp/aegis-stale-\(UUID().uuidString.prefix(8))",
                           isDirectory: true)
        try FileManager.default.createDirectory(at: staleDir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: staleDir) }
        let stalePath = staleDir.appendingPathComponent("s").path
        try check(ServiceManagementBoundary.prepareSocketPath(stalePath, owner: owner),
                  "missing socket path is ready without removal")
        let staleFD = bindTempSocket(stalePath)
        try check(staleFD >= 0, "stale test socket binds")
        if staleFD >= 0 { close(staleFD) }
        try check(chmod(stalePath, 0o600) == 0, "stale test socket is owner-only")
        var staleInfo = stat()
        try check(ServiceManagementBoundary.validateSocket(stalePath, owner: owner),
                  "stale owned socket passes validation")
        try check(!ServiceManagementBoundary.prepareSocketPath(stalePath, owner: owner + 1),
                  "stale socket with a different owner is refused")
        try check(lstat(stalePath, &staleInfo) == 0,
                  "refused stale socket is left untouched")
        try check(ServiceManagementBoundary.prepareSocketPath(stalePath, owner: owner),
                  "stale owned socket is removed")
        try check(lstat(stalePath, &staleInfo) != 0,
                  "removed stale socket path is gone")
        let wrongModeFD = bindTempSocket(stalePath)
        try check(wrongModeFD >= 0, "wrong-mode test socket binds")
        if wrongModeFD >= 0 { close(wrongModeFD) }
        try check(chmod(stalePath, 0o644) == 0, "wrong-mode socket is group-readable")
        try check(!ServiceManagementBoundary.prepareSocketPath(stalePath, owner: owner),
                  "stale socket with unsafe mode is refused")
        try check(lstat(stalePath, &staleInfo) == 0,
                  "unsafe stale socket is left untouched")
        let regularSocketPath = staleDir.appendingPathComponent("r").path
        try writePrivateFile(Data(), to: regularSocketPath)
        try check(!ServiceManagementBoundary.prepareSocketPath(regularSocketPath, owner: owner),
                  "regular file at stale socket path is refused")
        let targetPath = staleDir.appendingPathComponent("t").path
        try writePrivateFile(Data(), to: targetPath)
        let linkSocketPath = staleDir.appendingPathComponent("l").path
        try FileManager.default.createSymbolicLink(atPath: linkSocketPath,
            withDestinationPath: targetPath)
        try check(!ServiceManagementBoundary.prepareSocketPath(linkSocketPath, owner: owner),
                  "symlink at stale socket path is refused")
        try check(lstat(linkSocketPath, &staleInfo) == 0 &&
                  lstat(targetPath, &staleInfo) == 0,
                  "symlink and target at stale socket path are left untouched")
    }

    // Real Unix-domain socket tests for the management connection lifecycle.
    // This test process does not ignore SIGPIPE; SO_NOSIGPIPE on each accepted
    // socket must protect it. Reaching the final check proves the process
    // stayed alive through rejection, immediate disconnect and malformed I/O.
    private static func managementConnectionChecks() throws {
        let directory = URL(fileURLWithPath: "/tmp/aegis-conn-\(UUID().uuidString.prefix(8))",
                            isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("s").path
        let listener = bindTempSocket(path)
        try check(listener >= 0, "connection test listener binds")
        guard listener >= 0 else { return }
        defer { close(listener) }
        try check(chmod(path, 0o600) == 0, "connection test socket is owner-only")
        try check(listen(listener, 32) == 0, "connection test listener listens")

        let capabilities = ServiceActivationPolicy.all(environment: [:], probe: { _ in false })
        let evaluation = ServicePinPolicyEvaluation(policy: .standard, reason: nil)
        let controlLock = NSLock()
        var denyAll = false
        var holdDenied = false
        var handled = 0
        let heldSignal = DispatchSemaphore(value: 0)
        let releaseDenied = DispatchSemaphore(value: 0)
        let logLock = NSLock()
        var logLines: [String] = []
        let stateLock = NSLock()
        var running = true
        func runningNow() -> Bool {
            stateLock.lock(); defer { stateLock.unlock() }
            return running
        }
        func stopServer() {
            stateLock.lock(); running = false; stateLock.unlock()
        }
        let authorizer: ServiceManagementServer.Authorizer = { _, _ in
            controlLock.lock()
            handled += 1
            let deny = denyAll
            let hold = holdDenied
            controlLock.unlock()
            if deny {
                if hold {
                    heldSignal.signal()
                    _ = releaseDenied.wait(timeout: .now() + .seconds(2))
                }
                return .denied(.unauthorizedPeer, stage: "validity", osStatus: -67050)
            }
            return .authorized
        }
        func waitForHandled(_ count: Int) -> Bool {
            let deadline = DispatchTime.now() + .seconds(3)
            while DispatchTime.now() < deadline {
                controlLock.lock()
                let current = handled
                controlLock.unlock()
                if current >= count { return true }
                usleep(10_000)
            }
            return false
        }
        let acceptDone = DispatchSemaphore(value: 0)
        let handlers = DispatchGroup()
        DispatchQueue.global(qos: .utility).async {
            while runningNow() {
                var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&descriptor, 1, 100)
                guard ready > 0, descriptor.revents & Int16(POLLIN) != 0 else { continue }
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { continue }
                handlers.enter()
                DispatchQueue.global(qos: .utility).async {
                    _ = ServiceManagementServer.handleConnection(
                        fd: fd, evaluation: evaluation,
                        capabilities: capabilities, attempt: 1,
                        authorizer: authorizer,
                        log: { event, fields in
                            let line = ServiceLogger.line(event: event, fields: fields) ?? "invalid"
                            logLock.lock(); logLines.append(line); logLock.unlock()
                        })
                    close(fd)
                    handlers.leave()
                }
            }
            acceptDone.signal()
        }
        defer {
            stopServer()
            _ = acceptDone.wait(timeout: .now() + .seconds(2))
            _ = handlers.wait(timeout: .now() + .seconds(5))
        }

        func connectClient() -> Int32 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return -1 }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            let bytes = Array(path.utf8CString)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                for (index, byte) in bytes.enumerated() {
                    buffer[index] = UInt8(bitPattern: byte)
                }
            }
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if result != 0 { close(fd); return -1 }
            return fd
        }
        func readAll(_ fd: Int32, timeoutSeconds: Int = 3) -> Data {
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
        func send(_ fd: Int32, _ text: String) -> Bool {
            let data = Data(text.utf8)
            return data.withUnsafeBytes { buffer -> Bool in
                guard let base = buffer.baseAddress else { return false }
                var offset = 0
                while offset < data.count {
                    let sent = Darwin.send(fd, base.advanced(by: offset),
                                           data.count - offset, 0)
                    if sent <= 0 { return false }
                    offset += sent
                }
                return shutdown(fd, SHUT_WR) == 0
            }
        }
        func request(_ text: String) -> String {
            let fd = connectClient()
            guard fd >= 0 else { return "" }
            defer { close(fd) }
            guard send(fd, text) else { return "" }
            return String(decoding: readAll(fd), as: UTF8.self)
        }

        // Successful legitimate request.
        let ok = request("{\"command\":\"status\"}")
        try check(ok.contains("\"result\":\"ok\"") && ok.contains("\"command\":\"status\""),
                  "management connection returns a legitimate status response")

        // Malformed and oversized requests are denied without harm.
        let malformed = request("not-json")
        try check(malformed.contains("\"result\":\"denied\"") &&
                  malformed.contains("malformed_request"),
                  "malformed management request is denied")
        let unknown = request("{\"command\":\"shutdown\"}")
        try check(unknown.contains("unknown_command"),
                  "unknown management command is denied")
        let oversized = request(String(repeating: "x", count: 300))
        try check(oversized.contains("too_large"),
                  "oversized management request is denied")

        // Partial request followed by immediate close is denied and harmless.
        let partial = connectClient()
        try check(partial >= 0, "partial request client connects")
        if partial >= 0 {
            _ = send(partial, "{\"command\":")
            close(partial)
        }
        usleep(100_000)
        try check(request("{\"command\":\"capabilities\"}")
                    .contains("\"command\":\"capabilities\""),
                  "legitimate request succeeds after a partial disconnected request")

        // Partial request that stalls until the read deadline.
        let stalled = connectClient()
        try check(stalled >= 0, "stalled request client connects")
        if stalled >= 0 {
            _ = Data("{\"command\":".utf8).withUnsafeBytes { buffer in
                Darwin.send(stalled, buffer.baseAddress, buffer.count, 0)
            }
            let response = String(decoding: readAll(stalled, timeoutSeconds: 5), as: UTF8.self)
            close(stalled)
            try check(response.contains("malformed_request"),
                      "stalled partial request hits the bounded deadline and is denied")
        }

        // Rejection and immediate disconnect, repeated. The client closes
        // before reading the denial so the service writes to a closed peer.
        controlLock.lock(); denyAll = true; handled = 0; controlLock.unlock()
        for _ in 0..<20 {
            let fd = connectClient()
            if fd >= 0 { close(fd) }
            try check(fd >= 0, "immediate-disconnect client connects")
        }
        usleep(200_000)
        // Deterministic closed-peer write: authorization is paused until the
        // client socket is closed, then the handler writes the denial.
        controlLock.lock(); holdDenied = true; controlLock.unlock()
        for _ in 0..<3 {
            let fd = connectClient()
            try check(fd >= 0, "closed-peer denial client connects")
            try check(heldSignal.wait(timeout: .now() + .seconds(2)) == .success,
                      "denied connection reaches authorization before client close")
            if fd >= 0 { close(fd) }
            releaseDenied.signal()
            usleep(50_000)
        }
        controlLock.lock(); holdDenied = false; controlLock.unlock()
        for _ in 0..<5 {
            let fd = connectClient()
            try check(fd >= 0, "denied client connects")
            if fd >= 0 {
                defer { close(fd) }
                let response = String(decoding: readAll(fd), as: UTF8.self)
                try check(response.contains("unauthorized_peer"),
                          "unauthorized peer receives a fixed denial")
            }
        }
        controlLock.lock()
        let deniedHandled = handled
        denyAll = false
        controlLock.unlock()
        try check(deniedHandled >= 8, "all denial connections were handled")
        try check(waitForHandled(deniedHandled), "denial handling settled")
        usleep(50_000)
        logLock.lock()
        let denialLogs = logLines.filter { $0.contains("stage=validity") && $0.contains("osstatus=-67050") }
        logLock.unlock()
        try check(!denialLogs.isEmpty,
                  "management denial logs the fixed stage and OSStatus")
        try check(request("{\"command\":\"status\"}").contains("\"result\":\"ok\""),
                  "legitimate request succeeds after repeated rejection and disconnects")

        // Concurrent clients and a slow partial request do not block a valid
        // request. The sequential legacy handler would have blocked two seconds.
        let slow = connectClient()
        try check(slow >= 0, "slow concurrent client connects")
        if slow >= 0 {
            _ = Data("{\"command\":".utf8).withUnsafeBytes { buffer in
                Darwin.send(slow, buffer.baseAddress, buffer.count, 0)
            }
        }
        let concurrent = DispatchGroup()
        let resultLock = NSLock()
        var successes = 0
        for _ in 0..<8 {
            concurrent.enter()
            DispatchQueue.global(qos: .utility).async {
                let response = request("{\"command\":\"status\"}")
                if response.contains("\"result\":\"ok\"") {
                    resultLock.lock(); successes += 1; resultLock.unlock()
                }
                concurrent.leave()
            }
        }
        let started = DispatchTime.now().uptimeNanoseconds
        let quick = request("{\"command\":\"status\"}")
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        try check(quick.contains("\"result\":\"ok\"") && elapsedMs < 1_500,
                  "legitimate request is not blocked by a slow or concurrent client")
        try check(concurrent.wait(timeout: .now() + .seconds(8)) == .success,
                  "concurrent clients finish within the bound")
        resultLock.lock()
        let completed = successes
        resultLock.unlock()
        try check(completed == 8, "all concurrent clients receive valid responses")
        if slow >= 0 { close(slow) }
        usleep(100_000)

        try check(getpid() > 0 && request("{\"command\":\"status\"}")
                    .contains("\"result\":\"ok\""),
                  "test process remains alive and serving after all socket failures")
    }
}

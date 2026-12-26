import Darwin
import Foundation

enum TestState {
    static var passed = 0
    static var failed = 0
}

func check(_ condition: Bool, _ name: String, _ detail: String = "") {
    if condition {
        TestState.passed += 1
        print("PASS \(name)")
    } else {
        TestState.failed += 1
        print("FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    check(actual == expected, name, "got \(actual), expected \(expected)")
}

func checkThrows(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        check(false, name, "no error")
    } catch {
        check(true, name)
    }
}

func makeTempDirectory(_ prefix: String) -> String {
    let pattern = "/private/tmp/\(prefix).XXXXXX"
    var template = Array(pattern.utf8CString)
    let path = template.withUnsafeMutableBufferPointer { buffer -> String in
        guard let result = mkdtemp(buffer.baseAddress!) else {
            fatalError("mkdtemp failed")
        }
        return String(cString: result)
    }
    _ = chmod(path, 0o700)
    return path
}

func currentIdentity() -> AccountIdentity {
    BridgeAccountPolicy.current()!
}

func ownPin() throws -> String {
    try CodeSignatureIdentity.ownCDHash()
}

func makeFixedPingDirectory(_ parent: String) throws -> String {
    let directory = parent + "/fixed-ping"
    guard mkdir(directory, 0o700) == 0 else { fatalError("mkdir fixed-ping") }
    _ = chmod(directory, 0o700)
    let lock = directory + "/listener.lock"
    let fd = open(lock, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { fatalError("create lock") }
    _ = chmod(lock, 0o600)
    close(fd)
    return directory
}

func makeConfiguration(
    socketPath: String,
    stateDirectory: String?,
    fixedPingDirectory: String,
    pin: String,
    peerIdentity: AccountIdentity,
    role: BridgeRole = .agent,
    serverReadTimeoutMs: Int = 500,
    requestTimeoutMs: Int = 1_000,
    fixedPingAppPath: String = "/nonexistent/AEGIS Fixed Ping.app"
) -> BridgeConfiguration {
    let identity = currentIdentity()
    return BridgeConfiguration(
        role: role,
        localIdentity: identity,
        peerIdentity: peerIdentity,
        peerPin: pin,
        socketPath: socketPath,
        stateDirectory: stateDirectory,
        fixedPingStateDirectory: fixedPingDirectory,
        fixedPingAppPath: fixedPingAppPath,
        requestTimeoutMs: requestTimeoutMs,
        serverReadTimeoutMs: serverReadTimeoutMs,
        responseTimeoutMs: 1_000,
        requestMaxAgeMs: 30_000,
        futureSkewMs: 5_000,
        ledgerRetentionMs: 60_000,
        heartbeatIntervalMs: 100,
        staleAfterMs: 300,
        serverMaxWorkers: 4
    )
}

final class BridgeHarness {
    let root: String
    let socketPath: String
    let stateDirectory: String
    let fixedPingDirectory: String
    let config: BridgeConfiguration
    let services: ServiceControlling
    let presence: MockPresenceProvider
    var server: BridgeAgentServer
    private var stopped = false

    init(
        pin: String,
        services: ServiceControlling = MockServiceController(),
        presence: MockPresenceProvider = MockPresenceProvider(),
        peerIdentity: AccountIdentity? = nil,
        serverReadTimeoutMs: Int = 500,
        fixedPingExists: Bool = true,
        fixedPingAppPath: String = "/nonexistent/AEGIS Fixed Ping.app"
    ) throws {
        self.root = makeTempDirectory("aegis-bridge-test")
        self.socketPath = root + "/bridge.sock"
        self.stateDirectory = root + "/state"
        self.fixedPingDirectory = fixedPingExists
            ? try makeFixedPingDirectory(root)
            : root + "/missing-fixed-ping"
        self.services = services
        self.presence = presence
        self.config = makeConfiguration(
            socketPath: socketPath,
            stateDirectory: stateDirectory,
            fixedPingDirectory: fixedPingDirectory,
            pin: pin,
            peerIdentity: peerIdentity ?? currentIdentity(),
            serverReadTimeoutMs: serverReadTimeoutMs,
            fixedPingAppPath: fixedPingAppPath
        )
        self.server = try BridgeAgentServer(
            configuration: config,
            services: services,
            presence: presence
        )
        try server.start()
    }

    func client(pin: String? = nil, timeoutMs: Int = 1_000, peerIdentity: AccountIdentity? = nil) throws -> BridgeClient {
        let config = BridgeConfiguration(
            role: .manager,
            localIdentity: currentIdentity(),
            peerIdentity: peerIdentity ?? config.peerIdentity,
            peerPin: pin ?? config.peerPin,
            socketPath: socketPath,
            requestTimeoutMs: timeoutMs
        )
        return try BridgeClient(configuration: config)
    }

    func restartServer() throws {
        stop()
        server = try BridgeAgentServer(
            configuration: config,
            services: services,
            presence: presence
        )
        try server.start()
        stopped = false
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        server.stop()
    }

    func cleanup() {
        stop()
        try? FileManager.default.removeItem(atPath: root)
    }

    deinit {
        cleanup()
    }
}

func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        usleep(20_000)
    }
    return condition()
}

func connectRaw(socketPath: String, pin: String, timeoutSeconds: UInt64 = 2) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw TransportError.socketFailure }
    var keep = false
    defer { if !keep { close(fd) } }
    try AuthenticatedTransport.configure(fd)
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw TransportError.socketFailure }
    var address = try AuthenticatedTransport.address(socketPath)
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    let error = result == 0 ? 0 : errno
    let deadline = AuthenticatedTransport.deadline(seconds: timeoutSeconds)
    try AuthenticatedTransport.completeConnect(
        fd,
        result: result,
        connectErrno: error,
        timeoutSeconds: timeoutSeconds,
        until: deadline
    )
    try AuthenticatedTransport.authenticate(fd, uid: geteuid(), hash: pin)
    keep = true
    return fd
}

func rawCall(socketPath: String, pin: String, payload: Data, timeoutSeconds: UInt64 = 2) -> BridgeResponse? {
    guard let fd = try? connectRaw(socketPath: socketPath, pin: pin, timeoutSeconds: timeoutSeconds) else {
        return nil
    }
    defer { close(fd) }
    let deadline = AuthenticatedTransport.deadline(seconds: timeoutSeconds)
    guard (try? AuthenticatedTransport.writeFrame(fd, data: payload, until: deadline)) != nil else {
        return nil
    }
    guard let responseData = try? AuthenticatedTransport.readFrame(
        fd,
        timeoutSeconds: timeoutSeconds,
        until: deadline
    ), !responseData.isEmpty else { return nil }
    return try? BridgeResponse.decode(responseData)
}

func rawOversizedCall(socketPath: String, pin: String, byteCount: Int) -> BridgeResponse? {
    guard let fd = try? connectRaw(socketPath: socketPath, pin: pin) else { return nil }
    defer { close(fd) }
    let data = Data(repeating: 0x41, count: byteCount)
    let sent = data.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, data.count, 0) }
    guard sent > 0 else { return nil }
    _ = shutdown(fd, SHUT_WR)
    let deadline = AuthenticatedTransport.deadline(seconds: 2)
    guard let responseData = try? AuthenticatedTransport.readFrame(
        fd,
        timeoutSeconds: 2,
        until: deadline
    ), !responseData.isEmpty else { return nil }
    return try? BridgeResponse.decode(responseData)
}

func runProbe(probePath: String, socketPath: String) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: probePath)
    process.arguments = ["--probe", socketPath]
    process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return -1
    }
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning && Date() < deadline {
        usleep(20_000)
    }
    if process.isRunning {
        process.terminate()
        process.waitUntilExit()
        return -2
    }
    return process.terminationStatus
}

func runAllTests(ownPin: String, probePath: String) throws {
    try testProtocol()
    try testIdentityAndSignature(ownPin: ownPin)
    try testListenerInspector()
    try testStateStore(ownPin: ownPin)
    try testStateDirectoryAndStartupErrors(ownPin: ownPin)
    try testMockServices()
    try testDiagnosticsComponents(ownPin: ownPin)
    try testLoginStartup()
    try testSocketAndStaleRecovery(ownPin: ownPin)
    try testAgentClientIntegration(ownPin: ownPin)
    try testAuthenticationFailures(ownPin: ownPin, probePath: probePath)
    try testReplayAndRestart(ownPin: ownPin)
    try testMalformedAndTimeoutRecovery(ownPin: ownPin)
    try testClientTimeoutAtMostOnce(ownPin: ownPin)
    try testUnavailableServiceAndRecovery(ownPin: ownPin)
    try testLockedLiveControls(ownPin: ownPin)
    try testHeartbeatAndManagerRecovery(ownPin: ownPin)
    try testIncompleteConnectionCounter(ownPin: ownPin)
    try testManagerNavigationRetention(ownPin: ownPin)
}

func testProtocol() throws {
    let request = try BridgeRequest(operation: .heartbeat)
    checkEqual(try BridgeRequest.decode(request.encode()), request, "protocol request round trip")
    let serviceRequest = try BridgeRequest(operation: .serviceStart, argument: ApprovedService.fixedPing.rawValue)
    checkEqual(try BridgeRequest.decode(serviceRequest.encode()), serviceRequest, "protocol service request round trip")

    let response = BridgeResponse.success(requestID: request.requestID, fields: ["state": "serving", "uptime_s": "1"])
    let decoded = try BridgeResponse.decode(response.encode())
    checkEqual(decoded, response, "protocol response round trip")
    check(response.ok && response.code == .ok, "protocol success code")

    let badMagic = Data("WRONG\nrequest_id=\(request.requestID)\nnonce=\(request.nonce)\nissued_ms=\(request.issuedAtMs)\noperation=heartbeat\nargument=".utf8)
    checkThrows("protocol rejects bad request magic") { _ = try BridgeRequest.decode(badMagic) }
    let lines = String(data: try request.encode(), encoding: .utf8)!.components(separatedBy: "\n")
    checkThrows("protocol rejects missing request line") {
        _ = try BridgeRequest.decode(Data(lines.prefix(5).joined(separator: "\n").utf8))
    }
    checkThrows("protocol rejects extra request line") {
        _ = try BridgeRequest.decode(Data((lines + ["argument=extra"]).joined(separator: "\n").utf8))
    }
    checkThrows("protocol rejects CR in frame") {
        _ = try BridgeRequest.decode(Data((lines.joined(separator: "\r\n")).utf8))
    }
    checkThrows("protocol rejects NUL in frame") {
        _ = try BridgeRequest.decode(Data((lines.joined(separator: "\n") + "\0").utf8))
    }
    checkThrows("protocol rejects invalid UTF-8") {
        _ = try BridgeRequest.decode(Data([0x41, 0x0A, 0xFF, 0xFE]))
    }
    checkThrows("protocol rejects oversized frame") {
        let oversized = Data(repeating: 0x41, count: BridgeProtocol.maxFrameBytes + 1)
        _ = try BridgeRequest.decode(oversized)
    }
    checkThrows("protocol rejects lowercase request id") {
        _ = try BridgeRequest(
            requestID: request.requestID.lowercased(),
            operation: .heartbeat
        )
    }
    checkThrows("protocol rejects short nonce") {
        _ = try BridgeRequest(nonce: "abc", operation: .heartbeat)
    }
    checkThrows("protocol rejects uppercase nonce") {
        _ = try BridgeRequest(nonce: String(repeating: "A", count: 64), operation: .heartbeat)
    }
    checkThrows("protocol rejects zero issued timestamp") {
        _ = try BridgeRequest(issuedAtMs: 0, operation: .heartbeat)
    }
    checkThrows("protocol rejects unknown operation") {
        let payload = Data("""
        AEGIS-BRIDGE-REQUEST/1
        request_id=\(request.requestID)
        nonce=\(request.nonce)
        issued_ms=\(request.issuedAtMs)
        operation=shell
        argument=
        """.utf8)
        _ = try BridgeRequest.decode(payload)
    }
    checkThrows("protocol rejects argument on diagnostic request") {
        _ = try BridgeRequest(operation: .heartbeat, argument: "x")
    }
    checkThrows("protocol rejects missing service argument") {
        _ = try BridgeRequest(operation: .serviceStart, argument: "")
    }
    checkThrows("protocol rejects unknown service argument") {
        _ = try BridgeRequest(operation: .serviceStart, argument: "ollama")
    }

    check(
        try BridgeRequest(issuedAtMs: 1_000, operation: .heartbeat).isFresh(
            nowMs: 2_000, maxAgeMs: 30_000, futureSkewMs: 5_000
        ),
        "protocol accepts fresh request"
    )
    check(
        !(try BridgeRequest(issuedAtMs: 1_000, operation: .heartbeat).isFresh(
            nowMs: 32_000, maxAgeMs: 30_000, futureSkewMs: 5_000
        )),
        "protocol rejects expired request"
    )
    check(
        !(try BridgeRequest(issuedAtMs: 10_000, operation: .heartbeat).isFresh(
            nowMs: 1_000, maxAgeMs: 30_000, futureSkewMs: 5_000
        )),
        "protocol rejects far-future request"
    )
    check(
        try BridgeRequest(issuedAtMs: 10_000, operation: .heartbeat).isFresh(
            nowMs: 7_000, maxAgeMs: 30_000, futureSkewMs: 5_000
        ),
        "protocol accepts bounded clock skew"
    )
    check(
        !(try BridgeRequest(issuedAtMs: Int64.max, operation: .heartbeat).isFresh(
            nowMs: 2_000, maxAgeMs: 30_000, futureSkewMs: 5_000
        )),
        "protocol rejects overflowing far-future timestamp"
    )

    let badResponseCode = Data("""
    AEGIS-BRIDGE-RESPONSE/1
    request_id=\(request.requestID)
    ok=PASS
    code=replay_refused
    """.utf8)
    checkThrows("protocol rejects inconsistent response status") { _ = try BridgeResponse.decode(badResponseCode) }
    checkThrows("protocol rejects duplicate response field") {
        let payload = Data("""
        AEGIS-BRIDGE-RESPONSE/1
        request_id=\(request.requestID)
        ok=PASS
        code=ok
        state=serving
        state=serving
        """.utf8)
        _ = try BridgeResponse.decode(payload)
    }
    checkThrows("protocol rejects response field with equals in value") {
        let payload = Data("""
        AEGIS-BRIDGE-RESPONSE/1
        request_id=\(request.requestID)
        ok=PASS
        code=ok
        detail=a=b
        """.utf8)
        _ = try BridgeResponse.decode(payload)
    }
    checkThrows("protocol rejects response field with uppercase key") {
        let payload = Data("""
        AEGIS-BRIDGE-RESPONSE/1
        request_id=\(request.requestID)
        ok=PASS
        code=ok
        State=serving
        """.utf8)
        _ = try BridgeResponse.decode(payload)
    }
    checkThrows("protocol rejects too many response fields") {
        var lines = [
            "AEGIS-BRIDGE-RESPONSE/1",
            "request_id=\(request.requestID)",
            "ok=PASS",
            "code=ok",
        ]
        for index in 0..<(BridgeProtocol.maxFields + 1) {
            lines.append("field_\(index)=value")
        }
        _ = try BridgeResponse.decode(Data(lines.joined(separator: "\n").utf8))
    }
    checkThrows("protocol rejects unknown response code") {
        let payload = Data("""
        AEGIS-BRIDGE-RESPONSE/1
        request_id=\(request.requestID)
        ok=FAIL
        code=made_up
        """.utf8)
        _ = try BridgeResponse.decode(payload)
    }
    check(BridgeResponse.failure(requestID: request.requestID, code: .ok).code == .internalError,
          "protocol normalizes failure with ok code")
    check(BridgeCategory.allCases.contains(.staleHeartbeat) &&
          BridgeCategory.allCases.contains(.replayRefused) &&
          BridgeCategory.allCases.contains(.authenticationFailed),
          "protocol exposes diagnostic categories")
}

func testIdentityAndSignature(ownPin: String) throws {
    let identity = currentIdentity()
    checkEqual(identity.uid, 501, "identity current UID is 501")
    checkEqual(identity.accountName, "exampleuser", "identity current account name")
    check(BridgeAccountPolicy.currentMatches(BridgeAccountPolicy.manager), "identity matches manager policy")
    check(!BridgeAccountPolicy.currentMatches(BridgeAccountPolicy.agent), "identity rejects agent policy under UID 501")
    checkEqual(BridgeAccountPolicy.accountName(for: 502), "AEGISaegis", "identity resolves UID 502 account")
    checkEqual(BridgeAccountPolicy.identity(forUID: 502)?.homeDirectory, "/Users/AEGISaegis", "identity resolves UID 502 home")
    check(CodeSignatureIdentity.validPin(ownPin), "signature own pin format")
    check((try? CodeSignatureIdentity.verifySelf(expectedHash: ownPin)) != nil, "signature verifies own process")
    check((try? CodeSignatureIdentity.verifySelf(expectedHash: String(repeating: "0", count: 40))) == nil,
          "signature rejects zero pin")
    checkThrows("signature rejects invalid pin") {
        try CodeSignatureIdentity.verifySelf(expectedHash: "abc")
    }
    let executablePath = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
    checkEqual(
        CodeSignatureIdentity.inspectApp(
            path: "/nonexistent/AEGIS Missing.app",
            expectedIdentifier: "com.aegis.missing",
            recordedCDHash: ownPin
        ),
        .notInstalled,
        "signature inspect missing app is unavailable"
    )
    checkEqual(
        CodeSignatureIdentity.inspectApp(
            path: executablePath,
            expectedIdentifier: "com.aegis.management-bridge.tests",
            recordedCDHash: ownPin
        ),
        .verifiedRecorded,
        "signature inspect signed test binary matches pin"
    )
    checkEqual(
        CodeSignatureIdentity.inspectApp(
            path: executablePath,
            expectedIdentifier: "com.aegis.management-bridge.tests",
            recordedCDHash: String(repeating: "1", count: 40)
        ),
        .verifiedOtherBuild,
        "signature inspect signed test binary reports other build"
    )
    checkEqual(
        CodeSignatureIdentity.inspectApp(
            path: executablePath,
            expectedIdentifier: "com.aegis.wrong-identifier",
            recordedCDHash: ownPin
        ),
        .invalid,
        "signature inspect rejects wrong identifier"
    )
}

func testListenerInspector() throws {
    let root = makeTempDirectory("aegis-bridge-listener")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let expectedOwner = geteuid()
    let missing = ListenerInspector(stateDirectory: root + "/missing", expectedOwner: expectedOwner)
    checkEqual(missing.inspectFixedPing(), .unavailable, "listener missing directory is unavailable")

    let directory = try makeFixedPingDirectory(root)
    let inspector = ListenerInspector(stateDirectory: directory, expectedOwner: expectedOwner)
    checkEqual(inspector.inspectFixedPing(), .notDetected, "listener free lock is not detected")

    let lockPath = directory + "/listener.lock"
    let fd = open(lockPath, O_RDWR | O_CLOEXEC)
    check(fd >= 0, "listener test opens lock")
    if fd >= 0 {
        check(flock(fd, LOCK_EX | LOCK_NB) == 0, "listener test holds lock")
        checkEqual(inspector.inspectFixedPing(), .lockHeld, "listener held lock is detected")
        _ = flock(fd, LOCK_UN)
        close(fd)
        checkEqual(inspector.inspectFixedPing(), .notDetected, "listener released lock is not detected")
    }

    _ = chmod(lockPath, 0o644)
    checkEqual(inspector.inspectFixedPing(), .unavailable, "listener unsafe lock mode is unavailable")
    _ = chmod(lockPath, 0o600)
    _ = unlink(lockPath)
    check(symlink("bridge.lock", lockPath) == 0, "listener test creates symlink")
    checkEqual(inspector.inspectFixedPing(), .unavailable, "listener symlink lock is unavailable")
    _ = unlink(lockPath)
    let recreated = open(lockPath, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    if recreated >= 0 { close(recreated) }
    _ = chmod(directory, 0o755)
    checkEqual(inspector.inspectFixedPing(), .unavailable, "listener unsafe directory mode is unavailable")
    _ = chmod(directory, 0o700)
}

func testStateStore(ownPin: String) throws {
    let root = makeTempDirectory("aegis-bridge-state")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let stateDirectory = root + "/state"
    let store = try BridgeStateStore(directoryPath: stateDirectory, retentionMs: 10_000)
    check(store.healthCheck(), "state store healthy after create")
    let first = try BridgeRequest(operation: .heartbeat)
    check(try store.admit(first, nowMs: 1_000), "state store admits fresh request")
    check(!(try store.admit(first, nowMs: 1_001)), "state store refuses duplicate request")
    let sameNonce = try BridgeRequest(
        requestID: UUID().uuidString,
        nonce: first.nonce,
        issuedAtMs: 1_002,
        operation: .status
    )
    check(!(try store.admit(sameNonce, nowMs: 1_003)), "state store refuses duplicate nonce")
    let sameID = try BridgeRequest(
        requestID: first.requestID,
        nonce: BridgeProtocol.newNonce(),
        issuedAtMs: 1_004,
        operation: .status
    )
    check(!(try store.admit(sameID, nowMs: 1_005)), "state store refuses duplicate request ID")
    checkEqual(store.admissionCount(), 1, "state store counts one admission")

    checkThrows("state store refuses a second live owner") {
        _ = try BridgeStateStore(directoryPath: stateDirectory)
    }
    store.close()
    check(!store.healthCheck(), "state store unhealthy after close")

    let reopened = try BridgeStateStore(directoryPath: stateDirectory, retentionMs: 10_000)
    check(!(try reopened.admit(first, nowMs: 1_100)), "state store persists replay refusal across reopen")
    let second = try BridgeRequest(operation: .status)
    check(try reopened.admit(second, nowMs: 1_200), "state store admits after reopen")
    let third = try BridgeRequest(operation: .heartbeat)
    check(try reopened.admit(third, nowMs: 20_000, retentionMs: 10_000), "state store prunes expired rows and admits")
    checkEqual(reopened.admissionCount(), 1, "state store prune leaves current row")
    reopened.close()

    _ = chmod(stateDirectory, 0o755)
    checkThrows("state store rejects unsafe directory mode") {
        _ = try BridgeStateStore(directoryPath: stateDirectory)
    }
    _ = chmod(stateDirectory, 0o700)
    let finalStore = try BridgeStateStore(directoryPath: stateDirectory)
    finalStore.close()

    let symlinkRoot = makeTempDirectory("aegis-bridge-state-link")
    defer { try? FileManager.default.removeItem(atPath: symlinkRoot) }
    let real = symlinkRoot + "/real"
    _ = mkdir(real, 0o700)
    _ = chmod(real, 0o700)
    let link = symlinkRoot + "/link"
    check(symlink(real, link) == 0, "state store test creates symlink")
    checkThrows("state store rejects symlink directory") {
        _ = try BridgeStateStore(directoryPath: link)
    }
}

func testStateDirectoryAndStartupErrors(ownPin: String) throws {
    let agentState = BridgeConfiguration.productionStateDirectory(for: BridgeAccountPolicy.agent)
    checkEqual(agentState, "/Users/AEGISaegis/Library/AEGIS Management Bridge",
               "state directory uses dedicated user Library folder")
    check(!agentState.contains("Application Support"),
          "state directory does not use Application Support")
    checkEqual(
        BridgeConfiguration.productionAgent(pin: ownPin).stateDirectory,
        agentState,
        "production agent uses dedicated state directory"
    )
    check(BridgeConfiguration.productionManager(pin: ownPin).stateDirectory == nil,
          "production manager has no state directory")

    let root = makeTempDirectory("aegis-bridge-library")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let library = root + "/Library"
    check(mkdir(library, 0o700) == 0, "state directory test creates Library")
    _ = chmod(library, 0o700)
    let statePath = library + "/AEGIS Management Bridge"
    let store = try BridgeStateStore(directoryPath: statePath)
    var info = stat()
    let created = lstat(statePath, &info) == 0
    check(created && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
          "state directory created under Library")
    check((info.st_mode & 0o7777) == 0o700 && info.st_uid == geteuid(),
          "state directory is private and owned by current user")
    store.close()

    let missingLibrary = root + "/Missing/Library"
    let nestedStore = try BridgeStateStore(directoryPath: missingLibrary + "/AEGIS Management Bridge")
    var parentInfo = stat()
    check(lstat(missingLibrary, &parentInfo) == 0 && (parentInfo.st_mode & 0o7777) == 0o700,
          "missing state parent is created privately")
    nestedStore.close()

    let deniedLibrary = root + "/ReadOnlyLibrary"
    check(mkdir(deniedLibrary, 0o700) == 0, "state error test creates read-only parent")
    _ = chmod(deniedLibrary, 0o500)
    do {
        _ = try BridgeStateStore(directoryPath: deniedLibrary + "/AEGIS Management Bridge")
        check(false, "state create failure reports permission denied")
    } catch let error as BridgeStateError {
        let message = error.startupExplanation
        check(message.contains("Could not create state directory") &&
              message.contains(deniedLibrary + "/AEGIS Management Bridge") &&
              message.contains("Permission denied"),
              "state create failure reports permission denied", message)
    } catch {
        check(false, "state create failure reports permission denied", "\(error)")
    }
    _ = chmod(deniedLibrary, 0o700)

    let wrongModePath = root + "/SharedState"
    _ = mkdir(wrongModePath, 0o700)
    _ = chmod(wrongModePath, 0o755)
    do {
        _ = try BridgeStateStore(directoryPath: wrongModePath)
        check(false, "state directory mode failure names mode")
    } catch let error as BridgeStateError {
        let message = error.startupExplanation
        check(message.contains("failed a safety check") &&
              message.contains("mode 0755") &&
              message.contains("0700"),
              "state directory mode failure names mode", message)
    } catch {
        check(false, "state directory mode failure names mode", "\(error)")
    }

    let real = root + "/RealState"
    _ = mkdir(real, 0o700)
    _ = chmod(real, 0o700)
    let link = root + "/LinkState"
    check(symlink(real, link) == 0, "state error test creates symlink")
    do {
        _ = try BridgeStateStore(directoryPath: link)
        check(false, "state directory symlink failure names type")
    } catch let error as BridgeStateError {
        check(error.startupExplanation.contains("symbolic link"),
              "state directory symlink failure names type", error.startupExplanation)
    } catch {
        check(false, "state directory symlink failure names type", "\(error)")
    }

    let busyStore = try BridgeStateStore(directoryPath: statePath)
    do {
        _ = try BridgeStateStore(directoryPath: statePath)
        check(false, "state lock busy reports cause")
    } catch let error as BridgeStateError {
        let message = error.startupExplanation
        check(message.contains("already holds") && message.contains("state lock file"),
              "state lock busy reports cause", message)
    } catch {
        check(false, "state lock busy reports cause", "\(error)")
    }
    busyStore.close()

    let sidecarRoot = root + "/SidecarState"
    let sidecarStore = try BridgeStateStore(directoryPath: sidecarRoot)
    sidecarStore.close()
    let walPath = sidecarRoot + "/admissions.sqlite3-wal"
    let walFD = open(walPath, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    if walFD >= 0 { close(walFD) }
    do {
        _ = try BridgeStateStore(directoryPath: sidecarRoot)
        check(false, "state sidecar failure reports cause")
    } catch let error as BridgeStateError {
        let message = error.startupExplanation
        check(message.contains("sidecar") && message.contains("failed a safety check"),
              "state sidecar failure reports cause", message)
    } catch {
        check(false, "state sidecar failure reports cause", "\(error)")
    }

    let blockedLibrary = root + "/BlockedLibrary"
    _ = mkdir(blockedLibrary, 0o700)
    _ = chmod(blockedLibrary, 0o500)
    let blockedConfig = makeConfiguration(
        socketPath: root + "/blocked.sock",
        stateDirectory: blockedLibrary + "/AEGIS Management Bridge",
        fixedPingDirectory: library,
        pin: ownPin,
        peerIdentity: currentIdentity()
    )
    do {
        _ = try BridgeAgentServer(
            configuration: blockedConfig,
            services: MockServiceController(),
            presence: MockPresenceProvider()
        )
        check(false, "agent startup reports state directory cause")
    } catch let error as BridgeStateError {
        check(error.startupExplanation.contains("Could not create state directory") &&
              error.startupExplanation.contains("Permission denied"),
              "agent startup reports state directory cause", error.startupExplanation)
    } catch {
        check(false, "agent startup reports state directory cause", "\(error)")
    }
    _ = chmod(blockedLibrary, 0o700)

    let blockingDir = root + "/SocketBlock"
    _ = mkdir(blockingDir, 0o700)
    let blockingPath = blockingDir + "/bridge.sock"
    _ = mkdir(blockingPath, 0o700)
    let socketConfig = makeConfiguration(
        socketPath: blockingPath,
        stateDirectory: root + "/SocketState",
        fixedPingDirectory: library,
        pin: ownPin,
        peerIdentity: currentIdentity()
    )
    let socketServer = try BridgeAgentServer(
        configuration: socketConfig,
        services: MockServiceController(),
        presence: MockPresenceProvider()
    )
    do {
        try socketServer.start()
        check(false, "socket startup reports unsafe existing path")
    } catch let error as BridgeSocketError {
        check(error.explanation.contains("not a socket") && error.explanation.contains(blockingPath),
              "socket startup reports unsafe existing path", error.explanation)
    } catch {
        check(false, "socket startup reports unsafe existing path", "\(error)")
    }
}

func testMockServices() throws {
    let controller = MockServiceController(running: [])
    checkEqual(controller.controllerKind, "mock", "mock controller kind")
    var result = controller.perform(.start, on: .fixedPing)
    check(result.success && result.state == "running" && result.changed, "mock start running")
    result = controller.perform(.start, on: .fixedPing)
    check(result.success && result.state == "running" && !result.changed, "mock repeated start is idempotent")
    result = controller.perform(.restart, on: .fixedPing)
    check(result.success && result.changed && controller.instanceNumber(for: .fixedPing) == 2,
          "mock restart replaces instance")
    result = controller.perform(.stop, on: .fixedPing)
    check(result.success && result.state == "stopped" && result.changed, "mock stop running")
    result = controller.perform(.stop, on: .fixedPing)
    check(result.success && result.state == "stopped" && !result.changed, "mock repeated stop is idempotent")
    checkEqual(controller.operationCount(for: .fixedPing), 5, "mock operation count")

    controller.setAvailable(false, for: .conversationPilot)
    result = controller.perform(.start, on: .conversationPilot)
    check(!result.success && result.category == .serviceUnavailable && result.state == "unavailable",
          "mock unavailable service refuses start")
    controller.setAvailable(true, for: .conversationPilot)
    controller.failNext(.operationFailed, for: .conversationPilot)
    result = controller.perform(.start, on: .conversationPilot)
    check(!result.success && result.category == .operationFailed && !result.changed,
          "mock injected failure refuses once")
    result = controller.perform(.start, on: .conversationPilot)
    check(result.success && result.state == "running", "mock recovers after injected failure")

    let locked = LockedServiceController()
    for action in ServiceAction.allCases {
        let lockedResult = locked.perform(action, on: .fixedPing)
        check(!lockedResult.success && lockedResult.category == .approvalRequired && !lockedResult.changed,
              "locked live control refuses \(action.rawValue)")
    }
    check(locked.controllerKind == "locked" && locked.health(), "locked controller healthy and labelled")
}

func testDiagnosticsComponents(ownPin: String) throws {
    let root = makeTempDirectory("aegis-bridge-diag")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let fixed = try makeFixedPingDirectory(root)
    let store = try BridgeStateStore(directoryPath: root + "/state")
    defer { store.close() }
    let identity = currentIdentity()
    let config = makeConfiguration(
        socketPath: root + "/bridge.sock",
        stateDirectory: root + "/state",
        fixedPingDirectory: fixed,
        pin: ownPin,
        peerIdentity: identity
    )
    let services = MockServiceController()
    let presence = MockPresenceProvider()
    let healthy = BridgeDiagnostics(
        configuration: config,
        stateStore: store,
        services: services,
        presence: presence,
        socketIsActive: { true }
    )
    func request(_ op: BridgeOperation, argument: String = "") -> BridgeRequest {
        try! BridgeRequest(operation: op, argument: argument)
    }

    let identityResponse = healthy.execute(request(.verifyIdentity))
    check(identityResponse.ok && identityResponse.fields["agent_identity"] == "verified",
          "diagnostics identity verification succeeds")
    let selfTest = healthy.execute(request(.selfTest))
    check(selfTest.ok && selfTest.fields["checks"] == "6" && selfTest.fields["failed"] == "0",
          "diagnostics self-test passes all six checks")
    let readiness = healthy.execute(request(.checkReadiness))
    check(readiness.ok && readiness.fields["level"] == "ready",
          "diagnostics readiness passes healthy components")
    let listeners = healthy.execute(request(.inspectListeners))
    check(listeners.ok && listeners.fields["bridge_listener"] == "verified" &&
          listeners.fields["fixed_ping_listener"] == "not_detected",
          "diagnostics listener inspection reports bridge and lock")
    let summary = healthy.execute(request(.diagnosticSummary))
    check(summary.ok && summary.fields["summary"] == "agent_serving",
          "diagnostics sanitized summary succeeds")

    let noSocket = BridgeDiagnostics(
        configuration: config,
        stateStore: store,
        services: services,
        presence: presence,
        socketIsActive: { false }
    )
    let noSocketTest = noSocket.execute(request(.selfTest))
    check(!noSocketTest.ok && noSocketTest.code == .notReady &&
          noSocketTest.fields["check_listener"] == "fail",
          "diagnostics self-test fails when listener is unavailable")
    let noSocketReadiness = noSocket.execute(request(.checkReadiness))
    check(!noSocketReadiness.ok && noSocketReadiness.code == .notReady &&
          noSocketReadiness.fields["level"] == "not_ready",
          "diagnostics readiness fails when listener is unavailable")
    let noSocketListeners = noSocket.execute(request(.inspectListeners))
    check(!noSocketListeners.ok && noSocketListeners.code == .listenerUnavailable,
          "diagnostics listener inspection fails when bridge socket unavailable")

    let wrongAccountConfig = BridgeConfiguration(
        role: .agent,
        localIdentity: AccountIdentity(uid: 502, accountName: "AEGISaegis", homeDirectory: "/Users/AEGISaegis"),
        peerIdentity: identity,
        peerPin: ownPin,
        socketPath: config.socketPath,
        stateDirectory: root + "/state",
        fixedPingStateDirectory: fixed,
        fixedPingAppPath: config.fixedPingAppPath
    )
    let wrongAccount = BridgeDiagnostics(
        configuration: wrongAccountConfig,
        stateStore: store,
        services: services,
        presence: presence,
        socketIsActive: { true }
    )
    let wrongIdentity = wrongAccount.execute(request(.verifyIdentity))
    check(!wrongIdentity.ok && wrongIdentity.code == .wrongAccount,
          "diagnostics identity verification fails wrong account")
    let wrongReadiness = wrongAccount.execute(request(.checkReadiness))
    check(!wrongReadiness.ok && wrongReadiness.fields["check_identity"] == "fail",
          "diagnostics readiness fails wrong account")

    let badSignature = BridgeDiagnostics(
        configuration: makeConfiguration(
            socketPath: config.socketPath,
            stateDirectory: root + "/state",
            fixedPingDirectory: fixed,
            pin: String(repeating: "2", count: 40),
            peerIdentity: identity
        ),
        stateStore: store,
        services: services,
        presence: presence,
        socketIsActive: { true }
    )
    let badTest = badSignature.execute(request(.selfTest))
    check(!badTest.ok && badTest.fields["check_signature"] == "fail",
          "diagnostics self-test fails invalid self signature")
    let badSignatures = badSignature.execute(request(.verifySignatures))
    check(!badSignatures.ok && badSignatures.code == .signatureInvalid,
          "diagnostics signature verification fails invalid self signature")
    let badIdentity = badSignature.execute(request(.verifyIdentity))
    check(!badIdentity.ok && badIdentity.code == .signatureInvalid,
          "diagnostics identity verification fails invalid signature")
    let badSummary = badSignature.execute(request(.diagnosticSummary))
    check(!badSummary.ok && badSummary.code == .notReady,
          "diagnostics summary reports not ready on failure")
}

func testLoginStartup() throws {
    let executable = "/Users/Shared/AEGIS-management-bridge.Stage/AEGIS Management Bridge.app/Contents/MacOS/AEGISManagementBridge"
    let plan = try LoginStartup.planForAgent(executablePath: executable)
    let data = try plan.plistData()
    guard let plist = try PropertyListSerialization.propertyList(
        from: data, options: [], format: nil
    ) as? [String: Any] else {
        check(false, "startup plan plist parses")
        return
    }
    checkEqual(plist["Label"] as? String, "com.aegis.management-bridge.agent", "startup plan label")
    checkEqual(plist["ProgramArguments"] as? [String], [executable, "--agent"], "startup plan arguments")
    checkEqual(plist["RunAtLoad"] as? Bool, true, "startup plan RunAtLoad")
    let keepAlive = plist["KeepAlive"] as? [String: Bool]
    checkEqual(keepAlive?["SuccessfulExit"], false, "startup plan restarts only on failure")
    checkEqual(plist["LimitLoadToSessionType"] as? String, "Aqua", "startup plan session type")
    check((plist["StandardOutPath"] as? String)?.hasPrefix("/Users/AEGISaegis/Library/Logs/") == true,
          "startup plan log path under agent home")
    check((plist["UserName"] == nil) && (plist["Password"] == nil), "startup plan has no credentials")
    check(!LoginStartup.registeredByThisBuild && LoginStartup.statusText == "Prepared, not registered",
          "startup plan is prepared and not registered")
    checkThrows("startup plan rejects relative executable") {
        _ = try LoginStartup.planForAgent(executablePath: "relative/app")
    }

    let root = makeTempDirectory("aegis-bridge-plist")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let path = root + "/plan.plist"
    try data.write(to: URL(fileURLWithPath: path))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
    process.arguments = ["-lint", path]
    process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    checkEqual(process.terminationStatus, 0, "startup plan passes plutil lint")
}

func testSocketAndStaleRecovery(ownPin: String) throws {
    let root = makeTempDirectory("aegis-bridge-socket")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let socketPath = root + "/bridge.sock"
    let fixed = try makeFixedPingDirectory(root)
    let config = makeConfiguration(
        socketPath: socketPath,
        stateDirectory: root + "/state",
        fixedPingDirectory: fixed,
        pin: ownPin,
        peerIdentity: currentIdentity()
    )
    let services = MockServiceController()
    let presence = MockPresenceProvider()

    checkEqual(bridge_allow_directory_search(root, geteuid()), 0, "ACL helper sets directory search")
    let staleFD = socket(AF_UNIX, SOCK_STREAM, 0)
    var staleAddress = try AuthenticatedTransport.address(socketPath)
    let staleBound = withUnsafePointer(to: &staleAddress) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(staleFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    check(staleBound == 0, "socket test creates stale socket")
    _ = chmod(socketPath, 0o600)
    checkEqual(bridge_allow_socket_write(socketPath, geteuid()), 0, "ACL helper sets socket write")
    close(staleFD)

    let server = try BridgeAgentServer(configuration: config, services: services, presence: presence)
    try server.start()
    let client = try BridgeClient(configuration: BridgeConfiguration(
        role: .manager,
        localIdentity: currentIdentity(),
        peerIdentity: currentIdentity(),
        peerPin: ownPin,
        socketPath: socketPath,
        requestTimeoutMs: 1_000
    ))
    check(client.call(.heartbeat).ok, "socket stale recovery serves heartbeat")
    let socketInfo = try FileManager.default.attributesOfItem(atPath: socketPath)
    checkEqual((socketInfo[.posixPermissions] as? NSNumber)?.intValue, 0o600, "socket mode is 0600")
    checkEqual((socketInfo[.ownerAccountID] as? NSNumber)?.uint32Value, geteuid(), "socket owner is current user")
    server.stop()
    check(!FileManager.default.fileExists(atPath: socketPath), "socket removed after stop")

    _ = mkdir(root + "/blocked", 0o700)
    _ = chmod(root + "/blocked", 0o700)
    let blockedSocket = root + "/blocked/bridge.sock"
    let blockedFD = socket(AF_UNIX, SOCK_STREAM, 0)
    var blockedAddress = try AuthenticatedTransport.address(blockedSocket)
    let blockedBound = withUnsafePointer(to: &blockedAddress) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(blockedFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    check(blockedBound == 0, "socket test creates unsafe socket")
    _ = chmod(blockedSocket, 0o666)
    close(blockedFD)
    let blockedConfig = makeConfiguration(
        socketPath: blockedSocket,
        stateDirectory: root + "/state-blocked",
        fixedPingDirectory: fixed,
        pin: ownPin,
        peerIdentity: currentIdentity()
    )
    let blockedServer = try BridgeAgentServer(configuration: blockedConfig, services: services, presence: presence)
    checkThrows("socket refuses unsafe existing socket") { try blockedServer.start() }
}

func testAgentClientIntegration(ownPin: String) throws {
    let services = MockServiceController()
    let presence = MockPresenceProvider()
    let harness = try BridgeHarness(pin: ownPin, services: services, presence: presence)
    defer { harness.cleanup() }
    guard let client = try? harness.client() else {
        check(false, "integration client creates")
        return
    }
    let heartbeat = client.call(.heartbeat)
    check(heartbeat.ok && heartbeat.fields["state"] == "serving", "integration heartbeat succeeds")
    let status = client.call(.status)
    check(status.ok && status.fields["agent_uid"] == String(geteuid()) &&
          status.fields["presence_freebuff"] == "observed" &&
          status.fields["presence_fixed_ping"] == "not_observed" &&
          status.fields["presence_conversation_pilot"] == "unavailable" &&
          status.fields["presence_note"] == "presence_only_not_authorization" &&
          status.fields["listener_bridge"] == "verified" &&
          status.fields["listener_fixed_ping"] == "not_detected" &&
          status.fields["live_service_controls"] == "mock_only" &&
          status.fields["login_startup"] == "prepared_not_registered" &&
          status.fields["ready_level"] == "ready",
          "integration status reports all live fields")
    check(status.fields.values.allSatisfy { !$0.contains(harness.root) && !$0.contains("/Users/") },
          "integration status contains no paths")

    let identity = client.call(.verifyIdentity)
    check(identity.ok && identity.fields["agent_identity"] == "verified" &&
          identity.fields["manager_identity"] == "verified" &&
          identity.fields["manager_signature"] == "verified",
          "integration identity verification succeeds")
    let selfTest = client.call(.selfTest)
    check(selfTest.ok && selfTest.fields["result"] == "PASS" &&
          selfTest.fields["checks"] == "6" && selfTest.fields["failed"] == "0",
          "integration self-test succeeds")
    let signatures = client.call(.verifySignatures)
    check(signatures.ok && signatures.fields["self_signature"] == "verified" &&
          signatures.fields["self_cdhash"] == ownPin &&
          signatures.fields["fixed_ping_signature"] == "not_installed",
          "integration signature check reports self and missing installed app")
    let listeners = client.call(.inspectListeners)
    check(listeners.ok && listeners.fields["bridge_listener"] == "verified" &&
          listeners.fields["fixed_ping_listener"] == "not_detected" &&
          listeners.fields["conversation_pilot_listener"] == "unavailable",
          "integration listener inspection succeeds")
    let readiness = client.call(.checkReadiness)
    check(readiness.ok && readiness.fields["level"] == "ready" &&
          readiness.fields["check_identity"] == "pass" &&
          readiness.fields["check_listener"] == "pass" &&
          readiness.fields["login_startup"] == "prepared_not_registered",
          "integration readiness check succeeds")
    let summary = client.call(.diagnosticSummary)
    check(summary.ok && summary.fields["summary"] == "agent_serving" &&
          summary.fields["presence"] == "freebuff:observed,fixed_ping:not_observed,conversation_pilot:unavailable",
          "integration sanitized summary succeeds")
    check(summary.fields.values.allSatisfy { !$0.contains(harness.root) && !$0.contains("/Users/") },
          "integration diagnostic summary contains no paths")
    let snapshot = harness.server.snapshot()
    check(snapshot.listening && snapshot.authenticatedConnections >= 8 && snapshot.completedRequests >= 8,
          "integration server snapshot counts requests")
}

func testAuthenticationFailures(ownPin: String, probePath: String) throws {
    let harness = try BridgeHarness(pin: ownPin)
    defer { harness.cleanup() }
    guard let client = try? harness.client() else {
        check(false, "auth test client creates")
        return
    }
    checkThrows("auth client rejects wrong pin configuration") {
        _ = try harness.client(pin: String(repeating: "0", count: 40))
    }

    check(runProbe(probePath: probePath, socketPath: harness.socketPath) == 0,
          "auth server rejects differently signed probe process")
    check(waitUntil(1.5) { harness.server.snapshot().rejectedConnections >= 1 },
          "auth server records rejected probe")
    checkEqual(harness.server.snapshot().completedRequests, 0, "auth rejected probe executes no request")
    check(client.call(.heartbeat).ok, "auth server accepts valid peer after rejection")

    let beforeRejected = harness.server.snapshot().rejectedConnections
    guard let wrongPeerClient = try? harness.client(
        peerIdentity: AccountIdentity(uid: 502, accountName: "AEGISaegis", homeDirectory: "/Users/AEGISaegis")
    ) else {
        check(false, "auth wrong-UUID client creates")
        return
    }
    let wrongPeerResult = wrongPeerClient.call(.heartbeat)
    check(!wrongPeerResult.ok && wrongPeerResult.category == .wrongAccount,
          "auth client rejects wrong peer UID")
    checkEqual(harness.server.snapshot().rejectedConnections, beforeRejected,
          "auth wrong-UUID client never reaches server")

    guard let directFD = try? connectRaw(socketPath: harness.socketPath, pin: ownPin) else {
        check(false, "auth direct connection succeeds")
        return
    }
    do {
        var wrong = false
        do {
            try AuthenticatedTransport.authenticate(
                directFD,
                uid: geteuid(),
                hash: String(repeating: "0", count: 40)
            )
        } catch PeerIdentityError.invalidSignature {
            wrong = true
        }
        check(wrong, "auth transport rejects wrong pin on real socket")
    }
    close(directFD)

    let wrongExpectedServer = BridgeConfiguration(
        role: .agent,
        localIdentity: currentIdentity(),
        peerIdentity: AccountIdentity(uid: 502, accountName: "AEGISaegis", homeDirectory: "/Users/AEGISaegis"),
        peerPin: ownPin,
        socketPath: harness.root + "/wrong.sock",
        stateDirectory: harness.root + "/wrong-state",
        fixedPingStateDirectory: harness.fixedPingDirectory,
        fixedPingAppPath: "/nonexistent/AEGIS Fixed Ping.app",
        serverReadTimeoutMs: 500
    )
    let wrongServer = try BridgeAgentServer(
        configuration: wrongExpectedServer,
        services: MockServiceController(),
        presence: MockPresenceProvider()
    )
    try wrongServer.start()
    defer { wrongServer.stop() }
    let normalClient = BridgeConfiguration(
        role: .manager,
        localIdentity: currentIdentity(),
        peerIdentity: currentIdentity(),
        peerPin: ownPin,
        socketPath: wrongExpectedServer.socketPath,
        requestTimeoutMs: 1_000
    )
    let normal = try BridgeClient(configuration: normalClient)
    let rejected = normal.call(.heartbeat)
    check(!rejected.ok && rejected.category == .connectionClosed,
          "auth server configured for UID 502 refuses actual UID 501 peer")
    check(waitUntil(1.0) { wrongServer.snapshot().rejectedConnections >= 1 },
          "auth server records wrong local UID rejection")
    checkEqual(wrongServer.snapshot().completedRequests, 0, "auth wrong local UID executes no request")
}

func testReplayAndRestart(ownPin: String) throws {
    let services = MockServiceController()
    let harness = try BridgeHarness(pin: ownPin, services: services)
    defer { harness.cleanup() }
    guard let client = try? harness.client() else {
        check(false, "replay client creates")
        return
    }
    let start = try BridgeRequest(operation: .serviceStart, argument: ApprovedService.fixedPing.rawValue)
    let first = client.send(start)
    check(first.ok && first.fields["state"] == "running" && first.fields["changed"] == "yes",
          "replay first service start succeeds")
    let second = client.send(start)
    check(!second.ok && second.category == .replayRefused,
          "replay duplicate request is refused")
    checkEqual(services.operationCount(for: .fixedPing), 1, "replay duplicate does not execute twice")
    let nonceReuse = try BridgeRequest(
        requestID: UUID().uuidString,
        nonce: start.nonce,
        operation: .serviceStop,
        argument: ApprovedService.fixedPing.rawValue
    )
    let reused = client.send(nonceReuse)
    check(!reused.ok && reused.category == .replayRefused,
          "replay reused nonce with new request ID is refused")
    checkEqual(services.operationCount(for: .fixedPing), 1, "replay nonce reuse does not execute")
    checkEqual(services.state(of: .fixedPing), "running", "replay service state unchanged after refusals")

    do {
        try harness.restartServer()
    } catch {
        check(false, "replay server restart succeeds", "\(error)")
        return
    }
    guard let clientAfter = try? harness.client() else {
        check(false, "replay client recreates after restart")
        return
    }
    let afterRestart = clientAfter.send(start)
    check(!afterRestart.ok && afterRestart.category == .replayRefused,
          "replay refusal persists across agent restart")
    checkEqual(services.operationCount(for: .fixedPing), 1, "replay after restart does not execute")
    check(clientAfter.call(.heartbeat, timeoutMs: 1_000).ok, "replay server serves new request after restart")
}

func testMalformedAndTimeoutRecovery(ownPin: String) throws {
    let harness = try BridgeHarness(pin: ownPin, serverReadTimeoutMs: 400)
    defer { harness.cleanup() }
    guard let client = try? harness.client() else {
        check(false, "malformed client creates")
        return
    }
    let base = try BridgeRequest(operation: .heartbeat)
    let lines = String(data: try base.encode(), encoding: .utf8)!.components(separatedBy: "\n")
    let variants: [(String, Data)] = [
        ("garbage", Data("not a bridge frame".utf8)),
        ("bad magic", Data((["WRONG/1"] + Array(lines.dropFirst()) + ["argument="]).joined(separator: "\n").utf8)),
        ("unknown op", Data(lines.enumerated().map { index, line in
            index == 4 ? "operation=terminal" : line
        }.joined(separator: "\n").utf8)),
        ("bad nonce", Data(lines.enumerated().map { index, line in
            index == 2 ? "nonce=short" : line
        }.joined(separator: "\n").utf8)),
        ("extra line", Data((lines + ["argument=extra"]).joined(separator: "\n").utf8)),
        ("CRLF", Data(lines.joined(separator: "\r\n").utf8)),
        ("invalid UTF-8", Data([0x41, 0x0A, 0xFF, 0xFE, 0x00])),
    ]
    for (name, payload) in variants {
        let response = rawCall(socketPath: harness.socketPath, pin: ownPin, payload: payload)
        check(response?.code == .invalidRequest && response?.requestID == BridgeProtocol.unknownRequestID,
              "malformed \(name) is rejected")
    }
    let oversized = rawOversizedCall(socketPath: harness.socketPath, pin: ownPin, byteCount: 2_049)
    check(oversized?.code == .invalidRequest, "malformed oversized frame is rejected")
    let hugeFuture = try BridgeRequest(issuedAtMs: Int64.max, operation: .heartbeat)
    let hugeResponse = rawCall(socketPath: harness.socketPath, pin: ownPin, payload: try hugeFuture.encode())
    check(hugeResponse?.code == .expiredRequest && hugeResponse?.requestID == hugeFuture.requestID,
          "malformed overflowing timestamp is refused")
    check(client.call(.heartbeat).ok, "malformed server recovers for valid request")

    let partialFD = try connectRaw(socketPath: harness.socketPath, pin: ownPin)
    let half = Data(lines.joined(separator: "\n").prefix(20).utf8)
    _ = half.withUnsafeBytes { Darwin.send(partialFD, $0.baseAddress, half.count, 0) }
    usleep(650_000)
    let partialDeadline = AuthenticatedTransport.deadline(seconds: 1)
    let partialResponse = try? AuthenticatedTransport.readFrame(
        partialFD,
        timeoutSeconds: 1,
        until: partialDeadline
    )
    check((partialResponse ?? Data()).isEmpty, "server times out incomplete frame and closes")
    close(partialFD)
    check(client.call(.heartbeat).ok, "timeout server recovers for valid request")
    check(harness.server.snapshot().malformedRequests >= variants.count + 1,
          "server counts malformed requests")
    check(harness.server.snapshot().lastCategory != nil, "server records last diagnostic category")
}

func testClientTimeoutAtMostOnce(ownPin: String) throws {
    let services = MockServiceController()
    let harness = try BridgeHarness(pin: ownPin, services: services)
    defer { harness.cleanup() }
    services.setDelayMs(600, for: .fixedPing)
    guard let fastClient = try? harness.client(timeoutMs: 100) else {
        check(false, "timeout client creates")
        return
    }
    let request = try BridgeRequest(operation: .serviceRestart, argument: ApprovedService.fixedPing.rawValue)
    let timedOut = fastClient.send(request)
    check(!timedOut.ok && timedOut.category == .deadlineExceeded,
          "client response deadline is enforced")
    check(timedOut.elapsedMs < 550, "client timeout returns near its deadline")
    usleep(750_000)
    checkEqual(services.operationCount(for: .fixedPing), 1, "timed-out request executed at most once")
    guard let normal = try? harness.client(timeoutMs: 1_500) else {
        check(false, "timeout recovery client creates")
        return
    }
    let replay = normal.send(request)
    check(!replay.ok && replay.category == .replayRefused,
          "timed-out request remains admitted and cannot replay")
    check(normal.call(.heartbeat).ok, "agent recovers after client timeout")
}

func testUnavailableServiceAndRecovery(ownPin: String) throws {
    let services = MockServiceController(available: [.conversationPilot], running: [])
    let harness = try BridgeHarness(pin: ownPin, services: services)
    defer { harness.cleanup() }
    guard let client = try? harness.client() else {
        check(false, "service client creates")
        return
    }
    let unavailable = client.call(.serviceStart, argument: ApprovedService.fixedPing.rawValue)
    check(!unavailable.ok && unavailable.category == .serviceUnavailable &&
          unavailable.fields["state"] == "unavailable",
          "integration unavailable service refuses start")
    services.setAvailable(true, for: .fixedPing)
    services.failNext(.operationFailed, for: .fixedPing)
    let failed = client.call(.serviceStart, argument: ApprovedService.fixedPing.rawValue)
    check(!failed.ok && failed.category == .operationFailed,
          "integration mock failure reports operation failed")
    let started = client.call(.serviceStart, argument: ApprovedService.fixedPing.rawValue)
    check(started.ok && started.fields["state"] == "running" && started.fields["changed"] == "yes",
          "integration service recovers after failure")
    let stopped = client.call(.serviceStop, argument: ApprovedService.fixedPing.rawValue)
    check(stopped.ok && stopped.fields["state"] == "stopped", "integration service stops")
    let restarted = client.call(.serviceRestart, argument: ApprovedService.fixedPing.rawValue)
    check(restarted.ok && restarted.fields["state"] == "running" && restarted.fields["changed"] == "yes",
          "integration service restarts")

    let missingHarness = try BridgeHarness(pin: ownPin, fixedPingExists: false)
    defer { missingHarness.cleanup() }
    guard let missingClient = try? missingHarness.client() else {
        check(false, "missing listener client creates")
        return
    }
    let listeners = missingClient.call(.inspectListeners)
    check(listeners.ok && listeners.fields["fixed_ping_listener"] == "unavailable",
          "integration missing listener state is unavailable")
    let status = missingClient.call(.status)
    check(status.ok && status.fields["service_fixed_ping"] == "unavailable",
          "integration status marks missing listener unavailable")
}

func testLockedLiveControls(ownPin: String) throws {
    let harness = try BridgeHarness(pin: ownPin, services: LockedServiceController())
    defer { harness.cleanup() }
    guard let client = try? harness.client() else {
        check(false, "locked client creates")
        return
    }
    let status = client.call(.status)
    check(status.ok && status.fields["live_service_controls"] == "disabled",
          "locked live controls reported disabled in status")
    for action in ServiceAction.allCases {
        let result = client.call(action.operation, argument: ApprovedService.fixedPing.rawValue)
        check(!result.ok && result.category == .approvalRequired &&
              result.fields["controller"] == "locked" && result.fields["live_controls"] == "disabled",
              "locked live service control refuses \(action.rawValue)")
    }
    let readiness = client.call(.checkReadiness)
    check(readiness.ok && readiness.fields["live_controls"] == "disabled" &&
          readiness.fields["check_service_plane"] == "pass",
          "locked live controls pass readiness as locked")
}

func testHeartbeatAndManagerRecovery(ownPin: String) throws {
    var monitor = HeartbeatMonitor(staleAfterMs: 300)
    check(monitor.phase == .connecting, "heartbeat monitor starts connecting")
    monitor.recordFailure(.unavailable, atMs: 100)
    check(monitor.phase == .unavailable, "heartbeat monitor reports unavailable without success")
    monitor.recordSuccess(atMs: 500)
    check(monitor.phase == .connected, "heartbeat monitor connects after success")
    monitor.refresh(atMs: 700)
    check(monitor.phase == .connected, "heartbeat monitor remains fresh inside limit")
    monitor.refresh(atMs: 900)
    check(monitor.phase == .stale, "heartbeat monitor marks stale after limit")
    monitor.recordSuccess(atMs: 950)
    check(monitor.phase == .connected && monitor.lastFailure == nil, "heartbeat monitor recovers")
    monitor.recordFailure(.deadlineExceeded, atMs: 1_000)
    check(monitor.phase == .stale && monitor.lastFailure == .deadlineExceeded,
          "heartbeat monitor maps timeout to stale")
    monitor.recordSuccess(atMs: 1_100)
    monitor.recordFailure(.authenticationFailed, atMs: 1_200)
    check(monitor.phase == .unavailable && monitor.lastFailure == .authenticationFailed,
          "heartbeat monitor maps auth failure to unavailable")

    let missing = makeTempDirectory("aegis-bridge-missing")
    defer { try? FileManager.default.removeItem(atPath: missing) }
    let missingConfig = BridgeConfiguration(
        role: .manager,
        localIdentity: currentIdentity(),
        peerIdentity: currentIdentity(),
        peerPin: ownPin,
        socketPath: missing + "/bridge.sock",
        requestTimeoutMs: 300
    )
    let missingClient = try BridgeClient(configuration: missingConfig)
    let missingResult = missingClient.call(.heartbeat)
    check(!missingResult.ok && missingResult.category == .unavailable,
          "client reports unavailable when endpoint is absent")

    let harness = try BridgeHarness(pin: ownPin)
    defer { harness.cleanup() }
    guard let client = try? harness.client(timeoutMs: 300) else {
        check(false, "session client creates")
        return
    }
    let session = BridgeManagerSession(client: client, heartbeatIntervalMs: 80, staleAfterMs: 400)
    session.start()
    check(waitUntil(2.0) { session.currentSnapshot().phase == .connected },
          "manager session connects to agent")
    let connected = session.currentSnapshot()
    check(!connected.statusFields.isEmpty && connected.lastSuccessAt != nil,
          "manager session records status and last success")
    check((connected.readinessFields["level"] ?? "") == "ready",
          "manager session records readiness")

    harness.stop()
    check(waitUntil(2.0) { session.currentSnapshot().phase == .unavailable },
          "manager session reports disconnected endpoint")
    check(session.currentSnapshot().lastError == .unavailable,
          "manager session records unavailable category")

    do {
        try harness.restartServer()
    } catch {
        check(false, "manager recovery server restart")
        session.stop()
        return
    }
    check(waitUntil(3.0) { session.currentSnapshot().phase == .connected },
          "manager session recovers after agent restart")
    check(session.currentSnapshot().activity.contains { $0.operation == "Connection" && $0.outcome == "PASS" },
          "manager session records connection activity")
    session.refreshNow()
    usleep(300_000)
    let refreshed = session.currentSnapshot()
    check(refreshed.phase == .connected && refreshed.lastSuccessAt != nil,
          "manager session manual refresh keeps connected state")
    session.stop()
}

func testIncompleteConnectionCounter(ownPin: String) throws {
    let harness = try BridgeHarness(pin: ownPin, serverReadTimeoutMs: 200)
    defer { harness.cleanup() }
    guard let fd = try? connectRaw(socketPath: harness.socketPath, pin: ownPin) else {
        check(false, "counter test connects")
        return
    }
    check(waitUntil(1.5) { harness.server.snapshot().lastCategory == .deadlineExceeded },
          "counter test observes read timeout")
    let timedOut = harness.server.snapshot()
    checkEqual(timedOut.completedRequests, 0, "incomplete connection does not count as answered")
    check(timedOut.lastCategory == .deadlineExceeded, "incomplete connection records timeout category")
    close(fd)
    guard let client = try? harness.client() else {
        check(false, "counter test client creates")
        return
    }
    check(client.call(.heartbeat).ok, "counter test serves request after timeout")
    check(waitUntil(1.0) { harness.server.snapshot().completedRequests == 1 },
          "answered request increments completed count")
}

func testManagerNavigationRetention(ownPin: String) throws {
    let harness = try BridgeHarness(pin: ownPin)
    defer { harness.cleanup() }
    guard let client = try? harness.client() else {
        check(false, "navigation test client creates")
        return
    }
    let session = BridgeManagerSession(client: client)
    let model = ManagerViewModel(session: session)
    model.navigation.page = .diagnostics
    var updated = ManagerSnapshot()
    updated.phase = .connected
    updated.lastSuccessAt = Date()
    updated.statusFields = ["agent_uid": "502"]
    model.applySnapshot(updated)
    check(model.navigation.page == .diagnostics && model.snapshot.statusFields["agent_uid"] == "502",
          "manager navigation retains page after snapshot update")
    model.navigation.page = .services
    model.applySnapshot(ManagerSnapshot())
    check(model.navigation.page == .services && model.snapshot.phase == .connecting,
          "manager navigation retains page after state reset")
}

@main
struct BridgeTestRunner {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let probeIndex = arguments.firstIndex(of: "--probe"), probeIndex + 1 < arguments.count {
            exit(runProbeMode(socketPath: arguments[probeIndex + 1]))
        }
        var probePath = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("bridge-probe")
            .path
        if let pathIndex = arguments.firstIndex(of: "--probe-path"), pathIndex + 1 < arguments.count {
            probePath = arguments[pathIndex + 1]
        }
        do {
            let pin = try CodeSignatureIdentity.ownCDHash()
            try runAllTests(ownPin: pin, probePath: probePath)
        } catch {
            TestState.failed += 1
            print("FAIL test harness: \(error)")
        }
        print("BRIDGE_TESTS passed=\(TestState.passed) failed=\(TestState.failed)")
        exit(TestState.failed == 0 ? 0 : 1)
    }

    private static func runProbeMode(socketPath: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return 2 }
        defer { close(fd) }
        do {
            try AuthenticatedTransport.configure(fd)
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return 3 }
            var address = try AuthenticatedTransport.address(socketPath)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            let connectError = result == 0 ? 0 : errno
            let deadline = AuthenticatedTransport.deadline(seconds: 1)
            try AuthenticatedTransport.completeConnect(
                fd,
                result: result,
                connectErrno: connectError,
                timeoutSeconds: 1,
                until: deadline
            )
            // This process has a different code signature from the test binary.
            // The server authenticates the peer and closes before any request read.
            let data = try AuthenticatedTransport.readFrame(
                fd,
                timeoutSeconds: 1,
                until: deadline
            )
            print("PROBE_CLOSED \(data.isEmpty ? "YES" : "NO")")
            return data.isEmpty ? 0 : 4
        } catch {
            print("PROBE_ERROR")
            return 5
        }
    }
}

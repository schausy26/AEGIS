import Darwin
import Foundation


// Phase 5.2 UID 502 user-session service agent. Invoked with the single
// argument `--service` by the reviewed LaunchAgent. It never enables a live
// capability, never starts Messages polling and never sends a message. It:
// - enforces the stable signature requirement and account/path checks,
// - bounds crash recovery and restart backoff,
// - holds the exclusive listener lock for its lifetime,
// - records bounded health updates,
// - serves a read-only, peer-authenticated management socket (deny-all until
//   a command-center CDHash pin is approved),
// - stops cleanly on SIGTERM/SIGINT and removes its socket.
enum ServiceAgent {
    static func run() -> Int32 {
        guard Array(CommandLine.arguments.dropFirst()) == ["--service"] else {
            return 1
        }
        guard getuid() == ServicePaths.uid, geteuid() == ServicePaths.uid,
              let entry = getpwuid(ServicePaths.uid),
              String(cString: entry.pointee.pw_name) == ServicePaths.userName,
              String(cString: entry.pointee.pw_dir) == ServicePaths.home else {
            emit(.lifecycle, [("state", "refused"), ("reason", "wrong_account")])
            return 1
        }
        do {
            _ = try ServiceHealthStore.ensureDirectory(ServicePaths.supportDirectory)
        } catch {
            emit(.lifecycle, [("state", "refused"), ("reason", "support_directory_unsafe")])
            return 1
        }

        let environment = ProcessInfo.processInfo.environment
        let capabilities = ServiceActivationPolicy.all(environment: environment)

        // Bounded crash recovery runs before signature and lock work so a
        // repeated startup failure cannot loop forever.
        var recovery: ServiceRecoveryState
        do {
            recovery = try ServiceRecoveryStore.load(from: ServicePaths.recoveryPath)
                ?? ServiceRecoveryState()
        } catch {
            writeHealth(state: .refused, reason: "recovery_unavailable",
                        capabilities: capabilities, launchAttempt: 0, listenerLock: "none")
            emit(.lifecycle, [("state", "refused"), ("reason", "recovery_unavailable")])
            return 1
        }
        let outcome = ServiceRecovery.recordLaunch(state: &recovery, at: Date(),
            policy: .standard)
        switch outcome {
        case .crashLoopStopped:
            writeHealth(state: .crashLoopStopped, reason: "crash_loop",
                        capabilities: capabilities, launchAttempt: recovery.launches.count + 1,
                        listenerLock: "none")
            emit(.recovery, [("result", "stopped"), ("reason", "crash_loop")])
            return 0
        case .start(let attempt, let backoffMilliseconds):
            do {
                try ServiceRecoveryStore.save(recovery, to: ServicePaths.recoveryPath)
            } catch {
                writeHealth(state: .refused, reason: "recovery_unavailable",
                            capabilities: capabilities, launchAttempt: attempt,
                            listenerLock: "none")
                return 1
            }
            emit(.recovery, [("result", "allowed"), ("attempt", String(attempt)),
                             ("backoff_ms", String(backoffMilliseconds))])
            if backoffMilliseconds > 0 {
                Thread.sleep(forTimeInterval: Double(backoffMilliseconds) / 1_000)
            }
            return runService(environment: environment, capabilities: capabilities,
                              attempt: attempt)
        }
    }

    private static func runService(environment: [String: String],
                                   capabilities: [ServiceCapabilityHealth],
                                   attempt: Int) -> Int32 {
        let executable = URL(fileURLWithPath: Bundle.main.executablePath
            ?? CommandLine.arguments[0]).standardizedFileURL.path
        var heldState: ProtectedState?
        let gate = ServiceStartupGate.check(
            uid: getuid(), euid: geteuid(),
            userName: ServicePaths.userName, homeDirectory: ServicePaths.home,
            executablePath: executable, environment: environment,
            verifySignature: { ServiceCodeVerification.verifyRequirement(path: $0) },
            acquireListenerLock: {
                do {
                    heldState = try ProtectedState(folder: ServicePaths.home
                        + "/Library/AEGIS Ping Bridge")
                    return .acquired
                } catch ProtectedStateError.listenerBusy {
                    return .busy
                } catch {
                    return .unavailable
                }
            })
        if case .refused(let refusal) = gate {
            let lifecycle = ServiceLifecycle()
            lifecycle.refuse(reason: refusal)
            writeHealth(state: .refused, reason: refusal.rawValue,
                        capabilities: capabilities, launchAttempt: attempt,
                        listenerLock: ServiceListenerLock.token(held: heldState != nil))
            emit(.lifecycle, [("state", "refused"), ("reason", refusal.rawValue)])
            return 1
        }

        let lifecycle = ServiceLifecycle { event in
            emit(.lifecycle, [("state", event.state.rawValue),
                              ("reason", event.reason ?? "none")])
        }
        guard lifecycle.markReady() else { return 1 }

        guard let boundSocket = bindManagementSocket() else {
            heldState = nil
            writeHealth(state: .refused, reason: "management_socket_unsafe",
                        capabilities: capabilities, launchAttempt: attempt,
                        listenerLock: ServiceListenerLock.token(held: heldState != nil))
            emit(.lifecycle, [("state", "refused"), ("reason", "management_socket_unsafe")])
            return 1
        }
        let listener = boundSocket.fd
        let socketPath = boundSocket.path
        var bound = stat()
        guard lstat(socketPath, &bound) == 0 else {
            close(listener)
            _ = ServiceSocketCleanup.unlinkIfOwned(path: socketPath,
                device: bound.st_dev, inode: bound.st_ino)
            heldState = nil
            writeHealth(state: .refused, reason: "management_socket_unsafe",
                        capabilities: capabilities, launchAttempt: attempt,
                        listenerLock: ServiceListenerLock.token(held: heldState != nil))
            return 1
        }

        let stop = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var running = true
        func isRunning() -> Bool {
            lock.lock(); defer { lock.unlock() }
            return running
        }
        func requestStop() {
            lock.lock()
            let wasRunning = running
            running = false
            lock.unlock()
            if wasRunning { stop.signal() }
        }

        // Only SIGTERM and SIGINT request graceful shutdown. The default
        // handlers are replaced so cleanup can run before process exit.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let signalQueue = DispatchQueue(label: "aegis.service.signals")
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        termSource.setEventHandler { requestStop() }
        intSource.setEventHandler { requestStop() }
        termSource.resume()
        intSource.resume()

        emit(.management, [("result", "ready"), ("mode", "read_only")])
        writeHealth(state: .ready, reason: "none", capabilities: capabilities,
                    launchAttempt: attempt,
                    listenerLock: ServiceListenerLock.token(held: heldState != nil))

        let heartbeatQueue = DispatchQueue(label: "aegis.service.health")
        let heartbeat = DispatchSource.makeTimerSource(queue: heartbeatQueue)
        heartbeat.schedule(deadline: .now() + .seconds(5), repeating: .seconds(5))
        heartbeat.setEventHandler {
            guard isRunning() else { return }
            // The shutdown path drains this queue before releasing the lock.
            writeHealth(state: .ready, reason: "none", capabilities: capabilities,
                        launchAttempt: attempt,
                        listenerLock: ServiceListenerLock.token(held: heldState != nil))
        }
        heartbeat.resume()

        // A write to an abruptly disconnected peer must never terminate the
        // service. SO_NOSIGPIPE is set on each accepted socket below; ignoring
        // SIGPIPE process-wide is the second layer of protection.
        signal(SIGPIPE, SIG_IGN)
        let connectionQueue = DispatchQueue(label: "aegis.service.management",
                                            attributes: .concurrent)
        let connectionSlots = DispatchSemaphore(value: 8)
        let acceptDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let pinPolicy = ServicePinPolicyEvaluator()
            while isRunning() {
                let accepted = acceptManagement(listener: listener)
                guard accepted >= 0 else {
                    if !isRunning() { break }
                    usleep(200_000)
                    continue
                }
                connectionSlots.wait()
                connectionQueue.async {
                    let evaluation = pinPolicy.evaluate(
                        publicKeyBase64: ServicePinKey.publicKeyBase64)
                    _ = ServiceManagementServer.handleConnection(
                        fd: accepted, evaluation: evaluation,
                        capabilities: capabilities, attempt: attempt)
                    close(accepted)
                    connectionSlots.signal()
                }
            }
            acceptDone.signal()
        }

        stop.wait()
        // Let the accept loop leave poll/accept before closing the listener.
        acceptDone.wait()

        heartbeat.cancel()
        // Drain any in-flight heartbeat before the lock and state change.
        heartbeatQueue.sync {}
        termSource.cancel()
        intSource.cancel()
        lifecycle.beginShutdown()
        close(listener)
        _ = ServiceSocketCleanup.unlinkIfOwned(path: socketPath,
            device: bound.st_dev, inode: bound.st_ino)
        // A clean stop resets the crash budget so the next approved start is
        // not counted against a previous incident.
        var reset = ServiceRecoveryState()
        try? ServiceRecoveryStore.save(reset, to: ServicePaths.recoveryPath)
        // Release the exclusive listener lock before publishing stopped health.
        heldState = nil
        lifecycle.finishShutdown()
        writeHealth(state: .stopped, reason: "none", capabilities: capabilities,
                    launchAttempt: attempt,
                    listenerLock: ServiceListenerLock.token(held: heldState != nil))
        emit(.shutdown, [("result", "clean")])
        return 0
    }

    // MARK: Management socket

    private static func bindManagementSocket() -> (fd: Int32, path: String)? {
        let path = ServicePaths.managementSocket
        let directory = ServicePaths.socketDirectory
        guard let _ = try? ServiceManagementBoundary.ensureSocketDirectory(
                  directory, owner: geteuid()) else {
            return nil
        }
        // A leftover socket owned by this account with owner-only mode is
        // removed. Any other object is refused. Only the bound socket is
        // unlinked at shutdown.
        guard ServiceManagementBoundary.prepareSocketPath(path, owner: geteuid()) else {
            return nil
        }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { return nil }
        guard let address = try? AuthenticatedTransport.address(path) else {
            close(listener)
            return nil
        }
        var addr = address
        let mask = umask(0o177)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(mask)
        guard bound == 0 else {
            close(listener)
            unlink(path)
            return nil
        }
        // Apply the least-privilege cross-account ACL after bind. The mode
        // remains 0600 owned by UID 502. Only UID 501 search on the locked
        // directory and write on the socket are added. No home directory or
        // support directory permission is changed.
        guard ServiceManagementBoundary.applyManagerAccess(
                  directory: directory, socket: path),
              ServiceManagementBoundary.validateDirectory(directory, owner: geteuid()),
              ServiceManagementBoundary.validateSocket(path, owner: geteuid()) else {
            close(listener)
            unlink(path)
            return nil
        }
        guard Darwin.listen(listener, 4) == 0 else {
            close(listener)
            unlink(path)
            return nil
        }
        return (listener, path)
    }

    private static func acceptManagement(listener: Int32) -> Int32 {
        var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&descriptor, 1, 200)
        guard ready > 0, descriptor.revents & Int16(POLLIN) != 0 else { return -1 }
        let fd = accept(listener, nil, nil)
        return fd >= 0 ? fd : -1
    }

    private static func writeHealth(state: ServiceLifecycleState, reason: String,
                                    capabilities: [ServiceCapabilityHealth],
                                    launchAttempt: Int, listenerLock: String) {
        let report = ServiceHealthReport(
            state: state, reason: reason,
            updatedAt: ISO8601DateFormatter.service.string(from: Date()),
            launchAttempt: launchAttempt, listenerLock: listenerLock,
            capabilities: capabilities, refresh: CrimsonRefreshReader.current())
        do {
            try ServiceHealthStore.write(report, to: ServicePaths.healthPath)
        } catch {
            emit(.lifecycle, [("state", state.rawValue), ("reason", "health_write_failed")])
        }
    }

    private static func emit(_ event: ServiceLogEvent, _ fields: [(String, String)]) {
        ServiceLogger.emit(event: event, fields: fields)
    }
}

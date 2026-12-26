import Darwin
import Foundation

/// The caller is the sole waiter. An unreaped child reserves its PID.
final class OwnedChild {
    private(set) var pid: pid_t = 0
    private(set) var status: Int32?

    func start(executable: String, arguments: [String], environment: [String], input: Int32, output: Int32, error: Int32) throws {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        var mask = sigset_t()
        sigemptyset(&mask)
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGTERM)
        sigaddset(&defaults, SIGINT)
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        for (source, destination) in [(input, STDIN_FILENO), (output, STDOUT_FILENO), (error, STDERR_FILENO)] {
            try check(posix_spawn_file_actions_adddup2(&actions, source, destination))
        }
        var argv = ([executable] + arguments).map { strdup($0) } + [nil]
        var envp = environment.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        guard argv.dropLast().allSatisfy({ $0 != nil }), envp.dropLast().allSatisfy({ $0 != nil })
        else { throw POSIXError(.ENOMEM) }
        try check(posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp))
    }

    func running() throws -> Bool {
        if status != nil || pid <= 1 { return false }
        var result: Int32 = 0
        while true {
            let waited = waitpid(pid, &result, WNOHANG)
            if waited == 0 { return true }
            if waited == pid { status = result; return false }
            if waited == -1 && errno == EINTR { continue }
            // Lose authority to signal if the kernel no longer recognizes our child.
            pid = 0
            throw POSIXError(.ECHILD)
        }
    }

    func stop(until deadline: UInt64, grace: UInt64 = 2_000_000_000) throws {
        guard try running() else { return }
        if kill(pid, SIGTERM) != 0 && errno != ESRCH { try check(errno) }
        let escalate = min(deadline, DispatchTime.now().uptimeNanoseconds + grace)
        while DispatchTime.now().uptimeNanoseconds < escalate {
            if try !running() { return }
            usleep(20_000)
        }
        if try running(), kill(pid, SIGKILL) != 0 && errno != ESRCH { try check(errno) }
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if try !running() { return }
            usleep(20_000)
        }
        guard try !running() else { throw POSIXError(.ETIMEDOUT) }
    }

    private func check(_ result: Int32) throws {
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
    }
}

import Darwin
import Foundation

enum FixedReplyError: Error {
    case invalidSender
    case helperFailedBeforeSubmission
    case deliveryUnknown
}

enum FixedReply {
    private static let eligibleAccounts =
        "every account whose service type is iMessage and enabled is true and connection status is connected"

    static func replyScript(to sender: String) throws -> String {
        // The policy accepts only '+' followed by bounded ASCII digits. No
        // sender-supplied AppleScript syntax can reach this literal.
        guard MessagePolicy.validSender(sender) else { throw FixedReplyError.invalidSender }
        return """
        on run
            set allowedHandle to "\(sender)"
            tell application id "com.apple.MobileSMS"
                set availableAccounts to \(eligibleAccounts)
                if (count of availableAccounts) is not 1 then error "Expected exactly one connected iMessage account"
                set selectedAccount to item 1 of availableAccounts
                set accountID to id of selectedAccount
                set selectedParticipant to participant id (accountID & ":" & allowedHandle) of selectedAccount
                if (handle of selectedParticipant) is not allowedHandle then error "Participant handle mismatch"
                send "\(MessagePolicy.reply)" to selectedParticipant
            end tell
        end run
        """
    }

    enum PreflightResult: String {
        case automationDenied = "AUTOMATION_DENIED"
        case appleEventTimeout = "APPLE_EVENT_TIMEOUT"
        case accountQueryFailed = "ACCOUNT_QUERY_FAILED"
        case noEligibleAccount = "NO_ELIGIBLE_ACCOUNT"
        case multipleEligibleAccounts = "MULTIPLE_ELIGIBLE_ACCOUNTS"
        case helperLaunchFailed = "HELPER_LAUNCH_FAILED"
        case helperDeadlineExceeded = "HELPER_DEADLINE_EXCEEDED"
        case pass = "PASS"
    }

    static let automationProbe = probe("""
        tell application id "com.apple.MobileSMS" to count of accounts
        return "PASS"
        """)

    static let eligibilityProbe = probe("""
        tell application id "com.apple.MobileSMS"
            set eligible to \(eligibleAccounts)
            set eligibleCount to count of eligible
        end tell
        if eligibleCount is 0 then return "NO_ELIGIBLE_ACCOUNT"
        if eligibleCount is 1 then return "PASS"
        return "MULTIPLE_ELIGIBLE_ACCOUNTS"
        """)

    static func probe(_ body: String) -> String {
        """
        try
            with timeout of 8 seconds
                \(body)
            end timeout
        on error number n
            if n is -1743 then return "AUTOMATION_DENIED"
            if n is -1712 then return "APPLE_EVENT_TIMEOUT"
            return "ACCOUNT_QUERY_FAILED"
        end try
        """
    }

    static func verifyAutomation() -> PreflightResult { diagnose(automationProbe) }

    static func verifyEligibleAccount() -> PreflightResult { diagnose(eligibilityProbe) }

    static func diagnose(_ source: String, executable: String = "/usr/bin/osascript",
                         budget: UInt64 = 15_000_000_000) -> PreflightResult {
        let output = Pipe()
        let reader = output.fileHandleForReading
        let writer = output.fileHandleForWriting
        defer { try? reader.close(); try? writer.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return .helperLaunchFailed }

        do {
            try run(Data(source.utf8), executable: executable, budget: budget, output: writer.fileDescriptor)
            try writer.close()
            var bytes = [UInt8](repeating: 0, count: 65)
            let count = Darwin.read(fd, &bytes, bytes.count)
            guard count > 0, count < bytes.count, bytes[count - 1] == 10,
                  let value = String(bytes: bytes.prefix(count - 1), encoding: .utf8),
                  let result = PreflightResult(rawValue: value),
                  result != .helperLaunchFailed, result != .helperDeadlineExceeded else { return .accountQueryFailed }
            var extra: UInt8 = 0
            guard Darwin.read(fd, &extra, 1) == 0 else { return .accountQueryFailed }
            return result
        } catch let failure as HelperFailure {
            switch failure.reason {
            case .deadline: return .helperDeadlineExceeded
            case .launch: return .helperLaunchFailed
            case .stdin, .exit: return .accountQueryFailed
            }
        } catch {
            return .accountQueryFailed
        }
    }

    static func send(to sender: String) throws {
        let source = try replyScript(to: sender)
        do {
            try run(Data(source.utf8))
        } catch let failure as HelperFailure {
            // A helper that received any source may have already sent an
            // Apple event. Never infer non-delivery from its exit status.
            if failure.wroteInput { throw FixedReplyError.deliveryUnknown }
            throw FixedReplyError.helperFailedBeforeSubmission
        }
    }

    struct HelperFailure: Error {
        enum Reason: Error, Equatable { case launch, stdin, deadline, exit }
        let reason: Reason
        let wroteInput: Bool
    }

    // Live calls use fixed argv (only "-"), environment and /dev/null for both
    // output streams. Only the no-send diagnostics capture bounded stdout.
    static func run(_ source: Data, executable: String = "/usr/bin/osascript", arguments: [String] = ["-"],
                    budget: UInt64 = 15_000_000_000, output: Int32? = nil) throws {
        let deadline = DispatchTime.now().uptimeNanoseconds + budget
        let input = Pipe()
        let reader = input.fileHandleForReading
        let writer = input.fileHandleForWriting
        defer { try? reader.close(); try? writer.close() }
        let fd = writer.fileDescriptor
        let null = open("/dev/null", O_RDWR | O_CLOEXEC)
        guard null >= 0 else { throw HelperFailure(reason: .launch, wroteInput: false) }
        defer { close(null) }
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw HelperFailure(reason: .launch, wroteInput: false)
        }

        let child = OwnedChild()
        do {
            try child.start(executable: executable, arguments: arguments,
                            environment: ["PATH=/usr/bin:/bin", "LANG=en_US.UTF-8"],
                            input: reader.fileDescriptor, output: output ?? null, error: null)
        } catch {
            throw HelperFailure(reason: .launch, wroteInput: false)
        }

        var offset = 0
        do {
            try reader.close()
            while offset < source.count {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else { throw HelperFailure.Reason.deadline }
                var item = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let wait = Int32(min((deadline - now) / 1_000_000 + 1, 50))
                let ready = poll(&item, 1, wait)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0, item.revents & Int16(POLLOUT) != 0 else { throw HelperFailure.Reason.stdin }
                guard DispatchTime.now().uptimeNanoseconds < deadline else { throw HelperFailure.Reason.deadline }
                let count = source.withUnsafeBytes {
                    Darwin.write(fd, $0.baseAddress!.advanced(by: offset), source.count - offset)
                }
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count > 0 else { throw HelperFailure.Reason.stdin }
                offset += count
            }
            guard DispatchTime.now().uptimeNanoseconds < deadline else { throw HelperFailure.Reason.deadline }
            try writer.close()
            while try child.running() {
                guard DispatchTime.now().uptimeNanoseconds < deadline else { throw HelperFailure.Reason.deadline }
                usleep(10_000)
            }
            guard DispatchTime.now().uptimeNanoseconds < deadline else { throw HelperFailure.Reason.deadline }
            guard child.status == 0 else { throw HelperFailure.Reason.exit }
        } catch {
            // Keep the stdin writer open until the exact child is stopped.
            // EOF could run a script buffered by osascript.
            try? child.stop(until: DispatchTime.now().uptimeNanoseconds + 2_000_000_000, grace: 500_000_000)
            let reason = (error as? HelperFailure.Reason) ?? .exit
            throw HelperFailure(reason: reason, wroteInput: offset > 0)
        }
    }
}

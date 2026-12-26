import Foundation

@main
struct FixedPingTests {
    static func main() throws {
        try scriptTests()
        diagnosticTests()
        try timeoutTests()
        preflightTests()
    }

    static func scriptTests() throws {
        let script = try FixedReply.replyScript(to: "+16125550123")
        let filter = "every account whose service type is iMessage and enabled is true and connection status is connected"
        precondition(script.contains(filter) && FixedReply.eligibilityProbe.contains(filter))
        precondition(script.contains("if (handle of selectedParticipant) is not allowedHandle"))
        precondition(script.contains("send \"AEGIS ONLINE\" to selectedParticipant"))
        precondition(FixedReply.automationProbe.contains("count of accounts"))
        precondition(!FixedReply.automationProbe.contains(filter))
        for probe in [FixedReply.automationProbe, FixedReply.eligibilityProbe] {
            precondition(!probe.contains("send ") && !probe.contains("participant") && !probe.contains("accountID"))
        }
        for source in [script, FixedReply.automationProbe, FixedReply.eligibilityProbe] {
            try compileWithoutExecuting(source)
        }

        for invalid in ["", "+01234567", "+12345", "+1234567890123456",
                        "+16125550123\"\nerror \"synthetic\"", "+１２３４５６７",
                        "+16125550123\u{301}", "+16125550123\\", "+16125550123\u{0}"] {
            do {
                _ = try FixedReply.replyScript(to: invalid)
                preconditionFailure("accepted invalid recipient")
            } catch FixedReplyError.invalidSender {}
        }
        let stdinFixture = """
        on run argv
            if (count of argv) is 0 then return "PASS"
            return "ACCOUNT_QUERY_FAILED"
        end run
        """
        precondition(FixedReply.diagnose(stdinFixture) == .pass)
        print("PASS: fixed reply and no-send script compilation, strict recipient validation, stdin with empty script argv")
    }

    static func compileWithoutExecuting(_ source: String) throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("aegis-\(UUID()).scpt")
        defer { try? FileManager.default.removeItem(at: output) }
        try FixedReply.run(Data(source.utf8), executable: "/usr/bin/osacompile", arguments: ["-o", output.path])
        precondition(FileManager.default.fileExists(atPath: output.path))
    }

    static func diagnosticTests() {
        for status: FixedReply.PreflightResult in [.pass, .noEligibleAccount, .multipleEligibleAccounts] {
            precondition(FixedReply.diagnose("return \"\(status.rawValue)\"") == status)
        }
        for (code, expected) in [(-1743, FixedReply.PreflightResult.automationDenied),
                                 (-1712, .appleEventTimeout), (-10000, .accountQueryFailed)] {
            let script = FixedReply.probe("error number \(code)")
            precondition(FixedReply.diagnose(script) == expected)
        }
        for invalid in ["PASS\nunexpected", "HELPER_LAUNCH_FAILED", String(repeating: "x", count: 100)] {
            let script = "return \"" + invalid.replacingOccurrences(of: "\n", with: "\" & linefeed & \"") + "\""
            precondition(FixedReply.diagnose(script) == .accountQueryFailed)
        }
        precondition(FixedReply.diagnose("return \"PASS\"", executable: "/nonexistent/aegis-fixture") == .helperLaunchFailed)
        precondition(FixedReply.diagnose("delay 3", budget: 250_000_000) == .helperDeadlineExceeded)
        print("PASS: allowlisted diagnostic categories, unexpected and overlong output, launch failure, and deadline")
    }

    static func timeoutTests() throws {
        for (bytes, executable, arguments, expected) in [
            (16, "/bin/sleep", ["20"], FixedReply.HelperFailure.Reason.deadline),
            (1_048_576, "/bin/sleep", ["20"], .deadline),
            (1_048_576, "/usr/bin/false", [], .stdin),
        ] {
            let start = DispatchTime.now().uptimeNanoseconds
            do {
                try FixedReply.run(Data(repeating: 65, count: bytes), executable: executable,
                                   arguments: arguments, budget: 250_000_000)
                preconditionFailure("unsuccessful helper returned success")
            } catch let failure as FixedReply.HelperFailure {
                precondition(failure.reason == expected)
                // A stall after partial writing or full submission cannot
                // soundly be reported as known non-delivery.
                if expected == .deadline { precondition(failure.wroteInput) }
            }
            precondition(DispatchTime.now().uptimeNanoseconds - start < 4_000_000_000)
        }
        do {
            try FixedReply.run(Data("error number -2700".utf8))
            preconditionFailure("nonzero helper returned success")
        } catch let failure as FixedReply.HelperFailure {
            precondition(failure.reason == .exit && failure.wroteInput)
        }
        print("PASS: helper stalls during execution and stdin, early pipe closure, and uncertainty after source submission")
    }

    static func preflightTests() {
        let normal = LaunchMode(arguments: [])
        let preflight = LaunchMode(arguments: ["--preflight-only"])
        let unknown = LaunchMode(arguments: ["--preflight-only", "--unexpected"])
        precondition(normal.canListen(approvedAccount: true) && !normal.canListen(approvedAccount: false))
        precondition(preflight.canCheckPermissions(approvedAccount: true))
        precondition(!preflight.canListen(approvedAccount: true))
        precondition(!preflight.canCheckPermissions(approvedAccount: false))
        precondition(!unknown.canListen(approvedAccount: true) && !unknown.canCheckPermissions(approvedAccount: true))

        enum FixtureError: Error { case schema }
        let schemaFailure = PermissionCheck.run(checkSchema: { throw FixtureError.schema },
                                               checkAutomation: { preconditionFailure("Automation ran after schema failure") },
                                               checkEligibility: { preconditionFailure("Eligibility ran after schema failure") })
        precondition(!schemaFailure.passed && !schemaFailure.schemaPassed && schemaFailure.automation == nil)
        let automationFailure = PermissionCheck.run(checkSchema: {}, checkAutomation: { .automationDenied },
                                                    checkEligibility: { preconditionFailure("Eligibility ran after denial") })
        precondition(!automationFailure.passed && automationFailure.eligibility == nil)
        let accountFailure = PermissionCheck.run(checkSchema: {}, checkAutomation: { .pass },
                                                 checkEligibility: { .noEligibleAccount })
        precondition(!accountFailure.passed && accountFailure.eligibility == .noEligibleAccount)
        let success = PermissionCheck.run(checkSchema: {}, checkAutomation: { .pass }, checkEligibility: { .pass })
        precondition(success.passed)
        precondition(success.summary == "Messages schema: PASS\nMessages Automation: PASS\nEligible iMessage account: PASS")

        // Preflight-only lifetime is bounded both after completion and from
        // launch, and dismissal (window close) still terminates immediately.
        precondition(PreflightLifetime.maximumLifetimeSeconds > 0 &&
                     PreflightLifetime.completionLifetimeSeconds > 0)
        precondition(PreflightLifetime.exitAt(launch: 1_000, completion: nil) == 1_120)
        precondition(PreflightLifetime.exitAt(launch: 1_000, completion: 1_010) == 1_040)
        precondition(PreflightLifetime.exitAt(launch: 1_000, completion: 1_110) == 1_120)
        precondition(PreflightLifetime.remaining(launch: 1_000, completion: 1_010,
                                                  now: 1_015) == 25)
        precondition(PreflightLifetime.remaining(launch: 1_000, completion: 1_010,
                                                  now: 5_000) == 0)
        print("PASS: preflight launch refusal, ordered permission checks, and bounded preflight lifetime")
    }
}

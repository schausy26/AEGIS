import Foundation

enum LaunchMode {
    case normal
    case preflightOnly
    case invalid

    init(arguments: [String]) {
        switch arguments {
        case []: self = .normal
        case ["--preflight-only"]: self = .preflightOnly
        default: self = .invalid
        }
    }

    func canCheckPermissions(approvedAccount: Bool) -> Bool {
        approvedAccount && self != .invalid
    }

    func canListen(approvedAccount: Bool) -> Bool {
        approvedAccount && self == .normal
    }
}

// A --preflight-only launch must never remain as an idle process after its
// work is done. The check still runs and its result stays visible for a
// bounded reading window. Window dismissal exits immediately. The hard cap
// bounds a launch where no check ever completes (for example a wrong-account
// launch or a startup prompt that is left open).
enum PreflightLifetime {
    static let maximumLifetimeSeconds: TimeInterval = 120
    static let completionLifetimeSeconds: TimeInterval = 30

    /// Exit time on a monotonic seconds clock. It is the earlier of the hard
    /// launch cap and the completion reading window.
    static func exitAt(launch: TimeInterval, completion: TimeInterval?) -> TimeInterval {
        let hard = launch + maximumLifetimeSeconds
        guard let completion else { return hard }
        return min(hard, completion + completionLifetimeSeconds)
    }

    /// Remaining delay from `now`, clamped to zero. Bounded and deterministic
    /// so the lifecycle policy can be tested without a running application.
    static func remaining(launch: TimeInterval, completion: TimeInterval?,
                          now: TimeInterval) -> TimeInterval {
        max(0, exitAt(launch: launch, completion: completion) - now)
    }
}

struct PermissionCheck {
    let schemaPassed: Bool
    let automation: FixedReply.PreflightResult?
    let eligibility: FixedReply.PreflightResult?

    var passed: Bool { schemaPassed && automation == .pass && eligibility == .pass }

    var summary: String {
        let schema = schemaPassed ? "PASS" : "SCHEMA_CHECK_FAILED"
        return """
        Messages schema: \(schema)
        Messages Automation: \(automation?.rawValue ?? "NOT_CHECKED")
        Eligible iMessage account: \(eligibility?.rawValue ?? "NOT_CHECKED")
        """
    }

    static func run(databasePath: String) -> Self {
        run(checkSchema: {
            try CheckedMessageSource(path: databasePath).verifySchema()
        }, checkAutomation: FixedReply.verifyAutomation, checkEligibility: FixedReply.verifyEligibleAccount)
    }

    // The schema and Apple Events checks have no sender or replay-state input.
    // Keep their order so a schema or Automation failure prevents later events.
    static func run(checkSchema: () throws -> Void,
                    checkAutomation: () -> FixedReply.PreflightResult,
                    checkEligibility: () -> FixedReply.PreflightResult) -> Self {
        do {
            try checkSchema()
        } catch {
            return Self(schemaPassed: false, automation: nil, eligibility: nil)
        }
        let automation = checkAutomation()
        let eligibility = automation == .pass ? checkEligibility() : nil
        return Self(schemaPassed: true, automation: automation, eligibility: eligibility)
    }
}

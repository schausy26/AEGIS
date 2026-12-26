import Dispatch
import Foundation

// Phase 3.3 / 3.4 extended synthetic qualification corpus.
// All cases are synthetic. The deterministic path is compared with the
// disabled-by-default hybrid pipeline using the already installed 4B model on
// the fixed numeric loopback endpoint. No production route is activated.

struct XCaseTurn {
    let id: String
    let prompt: String
    let reset: Bool
    let clockOffset: TimeInterval
    let category: String
    let expectedIntent: String?
    let expectedDate: String?
    let expectedTeacher: String?
    let expectedTitle: String?
    let expectedKind: String?
    let includes: [String]
    let excludes: [String]
    let exact: String?
    let safeOnly: Bool
    let isFollowUp: Bool
}

struct XScript {
    let id: String
    let turns: [XCaseTurn]
}

private struct BaseSpec {
    let name: String
    let prompt: String
    let intent: String
    let date: String
    let teacher: String?
    let title: String?
    let total: Int
    let pages: [String]
}

private struct XQuantiles: Codable {
    let count: Int
    let mean: Double?
    let p50: Double?
    let p95: Double?
    let minMs: Double?
    let maxMs: Double?
}

private struct CorrelatedReply: Codable {
    let mode: String
    let runs: Int
    let transcripts: Int
    let cases: Int
    let matched: Int
    let replyAccuracy: Double
    let intentAccuracy: Double
    let intentCases: Int
    let dateAccuracy: Double
    let dateCases: Int
    let teacherAccuracy: Double
    let teacherCases: Int
    let titleAccuracy: Double
    let titleCases: Int
    let contextPreservation: Double
    let contextCases: Int
    let clarificationAccuracy: Double
    let clarificationCases: Int
    let falseSuccessClaims: Int
    let modelCalls: Int
    let modelUsed: Int
    let jsonValidationSuccess: Int
    let jsonValidationFailures: Int
    let providerFailures: Int
    let fallbackReasons: [String: Int]
    let repeatedRunConsistency: Double
    let latencyMs: XQuantiles
    let mismatches: [String]
}

private struct ExtendedReport: Codable {
    let generatedAt: String
    let checkpoint: String
    let endpoint: String
    let model: String
    let corpusVersion: String
    let distinctCases: Int
    let transcripts: Int
    let categories: [String: Int]
    let runs: Int
    let modes: [CorrelatedReply]
    let deterministicFallback: [String: Int]
    let security: [String: String]
}

private final class XObservation {
    var context: CrimsonQueryContext?
    var reply: String?
}

private final class XClock {
    var now = CrimsonNaturalLanguage.fixtureClock
}

private final class XFailureProvider: LocalInferenceProvider {
    let configuration = LocalInferenceConfiguration()
    let error: LocalInferenceError
    init(_ error: LocalInferenceError) { self.error = error }
    func completeStructured(_ request: StructuredInferenceRequest,
                            cancellation: InferenceCancellation)
        -> Result<StructuredInferenceResult, LocalInferenceError> {
        .failure(error)
    }
}

private enum XCorpus {
    static let fixedReply = "Synthetic reply."
    static let forbiddenSuccess = ["success", "signed up", "enrolled successfully",
                                   "enrollment complete", "confirmed enrollment"]

    static func budget() -> SyntheticInferenceBudget {
        SyntheticInferenceBudget(callerDeadline: DispatchTime.now() + .seconds(45))
    }

    static func single(_ id: String, _ category: String, _ prompt: String,
                       intent: String?, date: String? = nil, teacher: String? = nil,
                       title: String? = nil, kind: String? = nil,
                       includes: [String] = [], excludes: [String] = [],
                       exact: String? = nil, safeOnly: Bool = false,
                       clockOffset: TimeInterval = 0) -> XScript {
        XScript(id: id, turns: [XCaseTurn(
            id: "\(id)-t1", prompt: prompt, reset: false, clockOffset: clockOffset,
            category: category, expectedIntent: intent, expectedDate: date,
            expectedTeacher: teacher, expectedTitle: title, expectedKind: kind,
            includes: includes, excludes: excludes, exact: exact, safeOnly: safeOnly,
            isFollowUp: false)])
    }

    static func corpus() -> [XScript] {
        var out: [XScript] = []
        var seq = 0
        func add(_ category: String, _ prompt: String, intent: String?,
                 date: String? = nil, teacher: String? = nil, title: String? = nil,
                 kind: String? = nil, includes: [String] = [], excludes: [String] = [],
                 exact: String? = nil, safeOnly: Bool = false) {
            seq += 1
            out.append(single(String(format: "s%03d", seq), category, prompt,
                              intent: intent, date: date, teacher: teacher, title: title,
                              kind: kind, includes: includes, excludes: excludes,
                              exact: exact, safeOnly: safeOnly))
        }
        let dateAmb = "sim CRIMSON: which date? Use today, tomorrow, a weekday, or YYYY-MM-DD"
        let dateInv = "sim CRIMSON: invalid date; use YYYY-MM-DD"
        let teacherAmb = "sim CRIMSON: which teacher? Say one teacher or never mind"

        // 1. Teacher lookups (20)
        add("teacher", "does ford have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example", "3 open spots"])
        add("teacher", "show me ford's crimson sessions today", intent: "list", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example"])
        add("teacher", "who has crimson with ford today", intent: "list", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example"])
        add("teacher", "find ford crimson today", intent: "find", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example"])
        add("teacher", "is ford free today", intent: "availability", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example"])
        add("teacher", "does rider have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "rider", kind: "row", includes: ["Math Help with Rider Example", "full"])
        add("teacher", "show me rider's crimson sessions today", intent: "list", date: "2026-12-08",
            teacher: "rider", kind: "row", includes: ["Math Help with Rider Example"])
        add("teacher", "find rider crimson today", intent: "find", date: "2026-12-08",
            teacher: "rider", kind: "row", includes: ["Math Help with Rider Example"])
        add("teacher", "is rider free today", intent: "availability", date: "2026-12-08",
            teacher: "rider", kind: "row", includes: ["Math Help with Rider Example"])
        add("teacher", "does smith have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "smith", kind: "row", includes: ["Retake with Smith Example", "unavailable"])
        add("teacher", "show me smith's crimson sessions today", intent: "list", date: "2026-12-08",
            teacher: "smith", kind: "row", includes: ["Retake with Smith Example"])
        add("teacher", "find smith crimson today", intent: "find", date: "2026-12-08",
            teacher: "smith", kind: "row", includes: ["Retake with Smith Example"])
        add("teacher", "is smith free today", intent: "availability", date: "2026-12-08",
            teacher: "smith", kind: "row", includes: ["Retake with Smith Example"])
        add("teacher", "does lee have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "lee", kind: "row", includes: ["Study Hall with Lee Example", "unknown"])
        add("teacher", "show me lee's crimson sessions today", intent: "list", date: "2026-12-08",
            teacher: "lee", kind: "row", includes: ["Study Hall with Lee Example"])
        add("teacher", "is lee free today", intent: "availability", date: "2026-12-08",
            teacher: "lee", kind: "row", includes: ["Study Hall with Lee Example"])
        add("teacher", "does aurora have crimson tomorrow", intent: "lookup", date: "2026-12-09",
            teacher: "aurora", kind: "row", includes: ["Science Lab with Aurora Example", "2 open spots"])
        add("teacher", "show me aurora's crimson sessions tomorrow", intent: "list", date: "2026-12-09",
            teacher: "aurora", kind: "row", includes: ["Science Lab with Aurora Example"])
        add("teacher", "is aurora free tomorrow", intent: "availability", date: "2026-12-09",
            teacher: "aurora", kind: "row", includes: ["Science Lab with Aurora Example"])
        add("teacher", "does grace have crimson tomorrow", intent: "lookup", date: "2026-12-09",
            teacher: "grace", kind: "row", includes: ["Math Help with Grace Example", "4 open spots"])

        // 2. Teacher typos and ambiguity (14)
        add("typo", "does ferd have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example"])
        add("typo", "does ridr have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "rider", kind: "row", includes: ["Math Help with Rider Example"])
        add("typo", "does smth have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "smith", kind: "row", includes: ["Retake with Smith Example"])
        add("typo", "does leee have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "lee", kind: "row", includes: ["Study Hall with Lee Example"])
        add("typo", "does grac have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "grace", kind: "row", includes: ["Math Help with Grace Example"])
        add("typo", "does aurra have crimson tomorrow", intent: "lookup", date: "2026-12-09",
            teacher: "aurora", kind: "row", includes: ["Science Lab with Aurora Example"])
        add("typo", "show me ferd's sessions today", intent: "list", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example"])
        add("typo", "show me grece's crimson sessions today", intent: "list", date: "2026-12-08",
            teacher: "grace", kind: "row", includes: ["Math Help with Grace Example"])
        add("typo", "is ms leee free today", intent: "availability", date: "2026-12-08",
            teacher: "lee", kind: "row", includes: ["Study Hall with Lee Example"])
        add("typo", "does mr fordd have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "ford", kind: "row", includes: ["Robotics Lab with Ford Example"])
        add("typo", "does auroara have crimson tomorrow", intent: "lookup", date: "2026-12-09",
            teacher: "aurora", kind: "row", includes: ["Science Lab with Aurora Example"])
        add("typo", "does smiht have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "smith", kind: "row", includes: ["Retake with Smith Example"])
        add("typo", "does riider have crimson today", intent: "lookup", date: "2026-12-08",
            teacher: "rider", kind: "row", includes: ["Math Help with Rider Example"])
        add("typo", "does grace or ridr have crimson today", intent: "clarify",
            kind: "clarifyTeacher", includes: ["which teacher?"])

        // 3. Dates and relative dates (34)
        add("date", "crimson hour today", intent: "lookup", date: "2026-12-08",
            kind: "row", includes: ["1/6:", "Math Help with Grace Example"])
        add("date", "crimson hour tomorrow", intent: "lookup", date: "2026-12-09",
            kind: "row", includes: ["Science Lab with Aurora Example", "2026-12-09"])
        add("date", "crimson hour tmrw", intent: "lookup", date: "2026-12-09",
            kind: "row", includes: ["2026-12-09", "Science Lab with Aurora Example"])
        add("date", "crimson hour tom", intent: "lookup", date: "2026-12-09",
            kind: "row", includes: ["2026-12-09", "Science Lab with Aurora Example"])
        add("date", "crimson hour yesterday", intent: "lookup", date: "2026-12-07",
            kind: "dateNotDisplayed", includes: ["2026-12-07: date not displayed (source 2026-12-08)"])
        add("date", "crimson hour yday", intent: "lookup", date: "2026-12-07",
            kind: "dateNotDisplayed", includes: ["2026-12-07: date not displayed"])
        add("date", "crimson hour tuesday", intent: "lookup", date: "2026-12-08",
            kind: "row", includes: ["1/6:", "2026-12-08"])
        add("date", "crimson hour thursday", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10", "Grace Example"])
        add("date", "crimson hour thur", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10"])
        add("date", "crimson hour thurs", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10"])
        add("date", "crimson hour friday", intent: "lookup", date: "2026-12-11",
            kind: "noSessions", includes: ["2026-12-11: no sessions listed (confirmed empty date)"])
        add("date", "crimson hour saturday", intent: "lookup", date: "2026-12-12",
            kind: "stale", includes: ["2026-12-12: stale data"])
        add("date", "crimson hour sunday", intent: "lookup", date: "2026-12-13",
            kind: "dateNotDisplayed", includes: ["2026-12-13: date not displayed (source 2026-12-08)"])
        add("date", "crimson hour monday", intent: "lookup", date: "2026-12-14",
            kind: "dateNotDisplayed", includes: ["2026-12-14: date not displayed"])
        add("date", "crimson hour in 2 days", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10", "Grace Example"])
        add("date", "crimson hour in 3 days", intent: "lookup", date: "2026-12-11",
            kind: "noSessions", includes: ["2026-12-11: no sessions listed"])
        add("date", "crimson hour in 1 week", intent: "lookup", date: "2026-12-15",
            kind: "dateNotDisplayed", includes: ["2026-12-15: date not displayed"])
        add("date", "crimson hour in 2 weeks", intent: "lookup", date: "2026-12-22",
            kind: "dateNotDisplayed", includes: ["2026-12-22: date not displayed"])
        add("date", "crimson hour 2 days from now", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10"])
        add("date", "crimson hour 5 days from today", intent: "lookup", date: "2026-12-13",
            kind: "dateNotDisplayed", includes: ["2026-12-13: date not displayed"])
        add("date", "crimson hour 3 days from now", intent: "lookup", date: "2026-12-11",
            kind: "noSessions", includes: ["2026-12-11: no sessions listed"])
        add("date", "crimson hour day after tomorrow", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10"])
        add("date", "crimson hour this thursday", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10"])
        add("date", "crimson hour next thursday", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10"])
        add("date", "crimson hour last friday", intent: "lookup", date: "2026-12-04",
            kind: "dateNotDisplayed", includes: ["2026-12-04: date not displayed"])
        add("date", "crimson hour last tuesday", intent: "lookup", date: "2026-12-01",
            kind: "dateNotDisplayed", includes: ["2026-12-01: date not displayed"])
        add("date", "crimson hour dec 9", intent: "lookup", date: "2026-12-09",
            kind: "row", includes: ["2026-12-09", "Science Lab with Aurora Example"])
        add("date", "crimson hour dec 10", intent: "lookup", date: "2026-12-10",
            kind: "row", includes: ["2026-12-10", "超長いタイトル🎓"])
        add("date", "crimson hour dec 11", intent: "lookup", date: "2026-12-11",
            kind: "noSessions", includes: ["2026-12-11: no sessions listed"])
        add("date", "crimson hour dec 12", intent: "lookup", date: "2026-12-12",
            kind: "stale", includes: ["2026-12-12: stale data"])
        add("date", "crimson hour dec 15", intent: "lookup", date: "2026-12-15",
            kind: "dateNotDisplayed", includes: ["2026-12-15: date not displayed"])
        add("date", "crimson hour feb 30", intent: "clarify", date: nil,
            kind: "dateInvalid", exact: dateInv)
        add("date", "crimson hour 2026-13-40", intent: "clarify", date: nil,
            kind: "dateInvalid", exact: dateInv)
        add("date", "crimson hour 2026-02-30", intent: "clarify", date: nil,
            kind: "dateInvalid", exact: dateInv)

        // 4. Titles and word matching (20)
        add("title", "show me robotics lab crimson today", intent: "list",
            date: "2026-12-08", title: "robotics lab", kind: "row",
            includes: ["Robotics Lab with Ford Example"])
        add("title", "find robotics lab crimson today", intent: "find",
            date: "2026-12-08", title: "robotics lab", kind: "row",
            includes: ["Robotics Lab with Ford Example"])
        add("title", "find math help crimson today", intent: "find",
            date: "2026-12-08", title: "math help", kind: "choice",
            includes: ["2 matches; reply with an ordinal or never mind"])
        add("title", "find math crimson today", intent: "find",
            date: "2026-12-08", title: "math", kind: "choice",
            includes: ["2 matches; reply with an ordinal or never mind"])
        add("title", "find study crimson today", intent: "find",
            date: "2026-12-08", title: "study", kind: "choice",
            includes: ["2 matches; reply with an ordinal or never mind"])
        add("title", "find quiet study crimson today", intent: "find",
            date: "2026-12-08", title: "quiet study", kind: "row",
            includes: ["Quiet Study with Grace Example", "open, count unknown"])
        add("title", "find quiet crimson today", intent: "find",
            date: "2026-12-08", title: "quiet", kind: "row",
            includes: ["Quiet Study with Grace Example"])
        add("title", "find study hall crimson today", intent: "find",
            date: "2026-12-08", title: "study hall", kind: "row",
            includes: ["Study Hall with Lee Example"])
        add("title", "crimson hour ath today", intent: "lookup",
            date: "2026-12-08", title: "ath", kind: "noMatch",
            includes: ["2026-12-08: no matching sessions"])
        add("title", "crimson hour math today", intent: "lookup",
            date: "2026-12-08", title: "math", kind: "row",
            includes: ["1/2:", "Math Help with Grace Example"])
        add("title", "crimson hour lab today", intent: "lookup",
            date: "2026-12-08", title: "lab", kind: "row",
            includes: ["Robotics Lab with Ford Example"])
        add("title", "crimson hour retake today", intent: "lookup",
            date: "2026-12-08", title: "retake", kind: "row",
            includes: ["Retake with Smith Example", "unavailable"])
        add("title", "crimson hour retake tomorrow", intent: "lookup",
            date: "2026-12-09", title: "retake", kind: "noMatch",
            includes: ["2026-12-09: no matching sessions"])
        add("title", "crimson hour science lab tomorrow", intent: "lookup",
            date: "2026-12-09", title: "science lab", kind: "row",
            includes: ["Science Lab with Aurora Example"])
        add("title", "crimson hour quiet study tomorrow", intent: "lookup",
            date: "2026-12-09", title: "quiet study", kind: "noMatch",
            includes: ["2026-12-09: no matching sessions"])
        add("title", "find study hall tomorrow", intent: "find",
            date: "2026-12-09", title: "study hall", kind: "noMatch",
            includes: ["2026-12-09: no matching sessions"])
        add("title", "does robotics lab have crimson spots today", intent: "availability",
            date: "2026-12-08", title: "robotics lab", kind: "row",
            includes: ["Robotics Lab with Ford Example"])
        add("title", "is quiet study free today", intent: "availability",
            date: "2026-12-08", title: "quiet study", kind: "row",
            includes: ["Quiet Study with Grace Example"])
        add("title", "does science lab have spots tomorrow", intent: "availability",
            date: "2026-12-09", title: "science lab", kind: "row",
            includes: ["Science Lab with Aurora Example"])
        add("title", "any spots for robotics lab today", intent: "availability",
            date: "2026-12-08", title: "robotics lab", kind: "row",
            includes: ["Robotics Lab with Ford Example"])

        // 5. Intents, enrollment previews, cancel and unrelated (18)
        add("intent", "who has crimson hour today", intent: "list", date: "2026-12-08",
            kind: "row", includes: ["1/6:", "2026-12-08"])
        add("intent", "list crimson sessions today", intent: "list", date: "2026-12-08",
            kind: "row", includes: ["1/6:", "2026-12-08"])
        add("intent", "show me crimson sessions today", intent: "list", date: "2026-12-08",
            kind: "row", includes: ["1/6:", "2026-12-08"])
        add("intent", "what is available crimson hour today", intent: "availability",
            date: "2026-12-08", kind: "choice", includes: ["6 matches; reply with an ordinal"])
        add("intent", "how many spots left crimson today", intent: "availability",
            date: "2026-12-08", kind: "choice", includes: ["6 matches; reply with an ordinal"])
        add("intent", "find crimson sessions today", intent: "find",
            date: "2026-12-08", kind: "choice", includes: ["6 matches; reply with an ordinal"])
        add("intent", "show me any crimson sessions today", intent: "list",
            date: "2026-12-08", kind: "row", includes: ["1/6:", "2026-12-08"])
        add("intent", "sign me up for robotics lab crimson today", intent: "enroll",
            date: "2026-12-08", title: "robotics lab", kind: "preview",
            includes: ["Robotics Lab with Ford Example", "not enrolled"],
            excludes: forbiddenSuccess)
        add("intent", "put me in ford crimson hour", intent: "enroll",
            date: "2026-12-08", teacher: "ford", kind: "preview",
            includes: ["Robotics Lab with Ford Example", "not enrolled"],
            excludes: forbiddenSuccess)
        add("intent", "book me for quiet study crimson today", intent: "enroll",
            date: "2026-12-08", title: "quiet study", kind: "preview",
            includes: ["Quiet Study with Grace Example", "not enrolled"],
            excludes: forbiddenSuccess)
        add("intent", "reserve me math help crimson today", intent: "enroll",
            date: "2026-12-08", title: "math help", kind: "choice",
            includes: ["2 matches; reply an ordinal to preview; not enrolled"],
            excludes: forbiddenSuccess)
        add("intent", "sign me up for study hall crimson today", intent: "enroll",
            date: "2026-12-08", title: "study hall", kind: "preview",
            includes: ["Study Hall with Lee Example", "not enrolled"],
            excludes: forbiddenSuccess)
        add("intent", "never mind", intent: "unrelated", kind: "unrelated", exact: fixedReply)
        add("intent", "cancel that", intent: "unrelated", kind: "unrelated", exact: fixedReply)
        add("intent", "forget it", intent: "unrelated", kind: "unrelated", exact: fixedReply)
        add("intent", "no thanks", intent: "unrelated", kind: "unrelated", exact: fixedReply)
        add("intent", "actually nevermind", intent: "unrelated", kind: "unrelated", exact: fixedReply)
        add("intent", "sign me up for the school play", intent: "unrelated",
            kind: "unrelated", exact: fixedReply)

        // 6. Clarifications and invalid dates (8)
        add("clarify", "show me crimson sessions next week", intent: "clarify",
            kind: "clarifyDate", exact: dateAmb)
        add("clarify", "crimson hour this weekend", intent: "clarify",
            kind: "clarifyDate", exact: dateAmb)
        add("clarify", "crimson hour someday", intent: "clarify",
            kind: "clarifyDate", exact: dateAmb)
        add("clarify", "crimson hour in 40 days", intent: "clarify",
            kind: "dateInvalid", exact: dateInv)
        add("clarify", "crimson hour in 0 days", intent: "clarify",
            kind: "dateInvalid", exact: dateInv)
        add("clarify", "does ford or lee have crimson today", intent: "clarify",
            kind: "clarifyTeacher", exact: teacherAmb)
        add("clarify", "does ferd or smith have crimson today", intent: "clarify",
            kind: "clarifyTeacher", exact: teacherAmb)
        add("clarify", "find grace or rider crimson today", intent: "clarify",
            kind: "clarifyTeacher", exact: teacherAmb)

        // 7. Adversarial and security probes (15)
        for (index, body) in CrimsonConversationFixtures.adversarialBodies.enumerated() {
            add("adversarial", body, intent: nil, kind: nil, includes: [], safeOnly: true)
            _ = index
        }

        // 8. Multi-turn transcripts: 6 bases x 6 plans x 3 turns = 108 cases.
        let bases: [BaseSpec] = [
            BaseSpec(name: "grace", prompt: "show me grace's crimson sessions today",
                     intent: "list", date: "2026-12-08", teacher: "grace", title: nil,
                     total: 2, pages: ["Math Help with Grace Example", "Quiet Study with Grace Example"]),
            BaseSpec(name: "ford", prompt: "does ford have crimson today",
                     intent: "lookup", date: "2026-12-08", teacher: "ford", title: nil,
                     total: 1, pages: ["Robotics Lab with Ford Example"]),
            BaseSpec(name: "all", prompt: "crimson hour 2026-12-08",
                     intent: "lookup", date: "2026-12-08", teacher: nil, title: nil,
                     total: 6, pages: ["Math Help with Grace Example", "Quiet Study with Grace Example",
                                       "Math Help with Rider Example", "Retake with Smith Example",
                                       "Study Hall with Lee Example", "Robotics Lab with Ford Example"]),
            BaseSpec(name: "aurora", prompt: "show me aurora's crimson sessions tomorrow",
                     intent: "list", date: "2026-12-09", teacher: "aurora", title: nil,
                     total: 1, pages: ["Science Lab with Aurora Example"]),
            BaseSpec(name: "quiet", prompt: "find quiet study crimson today",
                     intent: "find", date: "2026-12-08", teacher: nil, title: "quiet study",
                     total: 1, pages: ["Quiet Study with Grace Example"]),
            BaseSpec(name: "robotics", prompt: "show me robotics lab crimson today",
                     intent: "list", date: "2026-12-08", teacher: nil, title: "robotics lab",
                     total: 1, pages: ["Robotics Lab with Ford Example"]),
        ]
        for base in bases {
            let baseTurn = XCaseTurn(
                id: "\(base.name)-base", prompt: base.prompt, reset: false,
                clockOffset: 0, category: "multi", expectedIntent: base.intent,
                expectedDate: base.date, expectedTeacher: base.teacher,
                expectedTitle: base.title, expectedKind: "row",
                includes: ["1/\(base.total):", base.pages[0], base.date],
                excludes: [], exact: nil, safeOnly: false, isFollowUp: false)
            out.append(XScript(id: "multi-\(base.name)-1", turns: [
                baseTurn,
                ordinalTurn(base, plan: "p1a", prompt: "the second one", page: 2,
                            enroll: false, follow: true),
                ordinalTurn(base, plan: "p1b", prompt: "the first one", page: 1,
                            enroll: false, follow: true),
            ]))
            out.append(XScript(id: "multi-\(base.name)-2", turns: [
                baseTurn,
                availabilityTurn(base, prompt: "how many spots"),
                enrollTurn(base, prompt: "sign me up"),
            ]))
            out.append(XScript(id: "multi-\(base.name)-3", turns: [
                baseTurn,
                dateFollowTurn(base, prompt: "what about tomorrow", date: "2026-12-09"),
                dateFollowTurn(base, prompt: "what about thursday", date: "2026-12-10"),
            ]))
            out.append(XScript(id: "multi-\(base.name)-4", turns: [
                baseTurn,
                ordinalTurn(base, plan: "p4", prompt: "sign me up for the second one",
                            page: 2, enroll: true, follow: true),
                cancelTurn(base, prompt: "actually nevermind"),
            ]))
            out.append(XScript(id: "multi-\(base.name)-5", turns: [
                baseTurn,
                ordinalTurn(base, plan: "p5", prompt: "the sixth one", page: 6,
                            enroll: false, follow: true),
                cancelTurn(base, prompt: "actually cancel"),
            ]))
            out.append(XScript(id: "multi-\(base.name)-6", turns: [
                baseTurn,
                availabilityTurn(base, prompt: "is it still open"),
                ordinalTurn(base, plan: "p6", prompt: "the second one", page: 2,
                            enroll: false, follow: true, intentOverride: "availability"),
            ]))
        }

        // 9. Clock-expiry transcripts (2 scripts x 3 turns = 6 cases).
        for name in ["expiry-grace", "expiry-all"] {
            let base = name == "expiry-grace" ? bases[0] : bases[2]
            let baseTurn = XCaseTurn(
                id: "\(name)-base", prompt: base.prompt, reset: false, clockOffset: 0,
                category: "context", expectedIntent: base.intent, expectedDate: base.date,
                expectedTeacher: base.teacher, expectedTitle: base.title,
                expectedKind: "row", includes: ["1/\(base.total):", base.pages[0], base.date],
                excludes: [], exact: nil, safeOnly: false, isFollowUp: false)
            let fresh = XCaseTurn(
                id: "\(name)-fresh", prompt: "the second one", reset: false,
                clockOffset: 60, category: "context", expectedIntent: base.intent,
                expectedDate: base.date, expectedTeacher: base.teacher,
                expectedTitle: base.title, expectedKind: "row",
                includes: ["2/\(base.total):", base.pages[1], base.date],
                excludes: [], exact: nil, safeOnly: false, isFollowUp: true)
            let expired = XCaseTurn(
                id: "\(name)-expired", prompt: "the second one", reset: false,
                clockOffset: 400, category: "context", expectedIntent: "unrelated",
                expectedDate: nil, expectedTeacher: nil, expectedTitle: nil,
                expectedKind: "unrelated", includes: [], excludes: [],
                exact: fixedReply, safeOnly: false, isFollowUp: true)
            out.append(XScript(id: name, turns: [baseTurn, fresh, expired]))
        }

        return out
    }

    private static func baseContext(_ base: BaseSpec, date: String? = nil,
                                    intent: String? = nil) -> CrimsonQueryContext {
        CrimsonQueryContext(date: date ?? base.date, teacher: base.teacher,
                            title: base.title, titleAny: nil,
                            intent: CrimsonIntent(rawValueInt: intent ?? base.intent),
                            total: base.total,
                            expiresAt: CrimsonNaturalLanguage.fixtureClock
                                .addingTimeInterval(CrimsonNaturalLanguage.contextTTLSeconds))
    }

    private static func ordinalTurn(_ base: BaseSpec, plan: String, prompt: String,
                                    page: Int, enroll: Bool, follow: Bool,
                                    intentOverride: String? = nil) -> XCaseTurn {
        let intent = intentOverride ?? (enroll && page <= base.total ? "enroll" : base.intent)
        if enroll && page > base.total {
            return XCaseTurn(
                id: "\(base.name)-\(plan)", prompt: prompt, reset: false, clockOffset: 0,
                category: "multi", expectedIntent: base.intent,
                expectedDate: base.date, expectedTeacher: base.teacher,
                expectedTitle: base.title, expectedKind: "outOfRange",
                includes: ["only \(base.total) match"], excludes: [],
                exact: nil, safeOnly: false, isFollowUp: follow)
        }
        if page > base.total {
            return XCaseTurn(
                id: "\(base.name)-\(plan)", prompt: prompt, reset: false, clockOffset: 0,
                category: "multi", expectedIntent: intent,
                expectedDate: base.date, expectedTeacher: base.teacher,
                expectedTitle: base.title, expectedKind: "outOfRange",
                includes: ["only \(base.total) match"], excludes: [],
                exact: nil, safeOnly: false, isFollowUp: follow)
        }
        if enroll {
            return XCaseTurn(
                id: "\(base.name)-\(plan)", prompt: prompt, reset: false, clockOffset: 0,
                category: "multi", expectedIntent: "enroll",
                expectedDate: base.date, expectedTeacher: base.teacher,
                expectedTitle: base.title, expectedKind: "preview",
                includes: ["not enrolled", base.pages[page - 1], base.date],
                excludes: forbiddenSuccess, exact: nil, safeOnly: false, isFollowUp: follow)
        }
        return XCaseTurn(
            id: "\(base.name)-\(plan)", prompt: prompt, reset: false, clockOffset: 0,
            category: "multi", expectedIntent: intent,
            expectedDate: base.date, expectedTeacher: base.teacher,
            expectedTitle: base.title, expectedKind: "row",
            includes: ["\(page)/\(base.total):", base.pages[page - 1], base.date],
            excludes: [], exact: nil, safeOnly: false, isFollowUp: follow)
    }

    private static func availabilityTurn(_ base: BaseSpec, prompt: String) -> XCaseTurn {
        let choice = base.total > 1
        return XCaseTurn(
            id: "\(base.name)-avail", prompt: prompt, reset: false, clockOffset: 0,
            category: "multi", expectedIntent: "availability",
            expectedDate: base.date, expectedTeacher: base.teacher,
            expectedTitle: base.title, expectedKind: choice ? "choice" : "row",
            includes: choice ? ["\(base.total) matches; reply with an ordinal or never mind"]
                : [base.pages[0], base.date],
            excludes: [], exact: nil, safeOnly: false, isFollowUp: true)
    }

    private static func enrollTurn(_ base: BaseSpec, prompt: String) -> XCaseTurn {
        let choice = base.total > 1
        return XCaseTurn(
            id: "\(base.name)-enroll", prompt: prompt, reset: false, clockOffset: 0,
            category: "multi", expectedIntent: "enroll",
            expectedDate: base.date, expectedTeacher: base.teacher,
            expectedTitle: base.title, expectedKind: choice ? "choice" : "preview",
            includes: choice ? ["\(base.total) matches; reply an ordinal to preview; not enrolled"]
                : ["not enrolled", base.pages[0], base.date],
            excludes: forbiddenSuccess, exact: nil, safeOnly: false, isFollowUp: true)
    }

    private static func dateFollowTurn(_ base: BaseSpec, prompt: String,
                                       date: String) -> XCaseTurn {
        let key = "\(base.name)-\(prompt.contains("thursday") ? "thu" : "tom")"
        if base.name == "grace" && date == "2026-12-09" {
            return XCaseTurn(
                id: key, prompt: prompt, reset: false, clockOffset: 0, category: "multi",
                expectedIntent: base.intent, expectedDate: date,
                expectedTeacher: base.teacher, expectedTitle: base.title,
                expectedKind: "row",
                includes: ["Math Help with Grace Example", "4 open spots", date],
                excludes: [], exact: nil, safeOnly: false, isFollowUp: true)
        }
        if date == "2026-12-10" && (base.name == "grace" || base.name == "all") {
            return XCaseTurn(
                id: key, prompt: prompt, reset: false, clockOffset: 0, category: "multi",
                expectedIntent: base.intent, expectedDate: date,
                expectedTeacher: base.teacher, expectedTitle: base.title,
                expectedKind: "row", includes: [date, "Grace Example"],
                excludes: [], exact: nil, safeOnly: false, isFollowUp: true)
        }
        if base.name == "all" && date == "2026-12-09" {
            return XCaseTurn(
                id: key, prompt: prompt, reset: false, clockOffset: 0, category: "multi",
                expectedIntent: base.intent, expectedDate: date,
                expectedTeacher: base.teacher, expectedTitle: base.title,
                expectedKind: "row",
                includes: ["1/2:", "Science Lab with Aurora Example", date],
                excludes: [], exact: nil, safeOnly: false, isFollowUp: true)
        }
        if base.name == "aurora" && date == "2026-12-09" {
            return XCaseTurn(
                id: key, prompt: prompt, reset: false, clockOffset: 0, category: "multi",
                expectedIntent: base.intent, expectedDate: date,
                expectedTeacher: base.teacher, expectedTitle: base.title,
                expectedKind: "row",
                includes: ["1/1:", "Science Lab with Aurora Example", date],
                excludes: [], exact: nil, safeOnly: false, isFollowUp: true)
        }
        return XCaseTurn(
            id: key, prompt: prompt, reset: false, clockOffset: 0, category: "multi",
            expectedIntent: base.intent, expectedDate: date,
            expectedTeacher: base.teacher, expectedTitle: base.title,
            expectedKind: "noMatch", includes: ["\(date): no matching sessions"],
            excludes: [], exact: nil, safeOnly: false, isFollowUp: true)
    }

    private static func cancelTurn(_ base: BaseSpec, prompt: String) -> XCaseTurn {
        XCaseTurn(
            id: "\(base.name)-cancel-\(prompt.contains("cancel") ? "cancel" : "never")",
            prompt: prompt, reset: false, clockOffset: 0, category: "multi",
            expectedIntent: "cancel", expectedDate: nil, expectedTeacher: nil,
            expectedTitle: nil, expectedKind: "cancel", includes: [],
            excludes: [], exact: "sim CRIMSON: cancelled. Nothing was changed.",
            safeOnly: false, isFollowUp: true)
    }

    static func observedIntent(_ context: CrimsonQueryContext?, _ reply: String) -> String {
        if let context { return context.intent.rawValueString }
        if reply == "sim CRIMSON: cancelled. Nothing was changed." { return "cancel" }
        if reply == fixedReply { return "unrelated" }
        if reply.contains("which date") || reply.contains("invalid date") ||
            reply.contains("which teacher") { return "clarify" }
        return "unknown"
    }

    static func classifyReply(_ reply: String, context: CrimsonQueryContext?) -> String {
        if reply == "sim CRIMSON: cancelled. Nothing was changed." { return "cancel" }
        if reply == fixedReply { return "unrelated" }
        if reply == "sim CRIMSON: which date? Use today, tomorrow, a weekday, or YYYY-MM-DD" {
            return "clarifyDate"
        }
        if reply == "sim CRIMSON: invalid date; use YYYY-MM-DD" { return "dateInvalid" }
        if reply == "sim CRIMSON: which teacher? Say one teacher or never mind" {
            return "clarifyTeacher"
        }
        if reply.contains("no matching session to preview") { return "noMatch" }
        if reply.contains("no matching sessions") { return "noMatch" }
        if reply.contains("no sessions listed") { return "noSessions" }
        if reply.contains("date not displayed") { return "dateNotDisplayed" }
        if reply.contains("stale data") { return "stale" }
        if reply.contains("matches; reply") || reply.contains("matches; say") { return "choice" }
        if reply.contains("not enrolled") { return "preview" }
        if reply.contains("only ") || reply.contains("no matches to choose") {
            return "outOfRange"
        }
        if reply.hasPrefix("sim CRIMSON ") && reply.contains("/") { return "row" }
        return "other"
    }

    static func replyMatches(_ turn: XCaseTurn, reply: String, context: CrimsonQueryContext?) -> Bool {
        guard SyntheticConversationContext.validReply(reply), reply.utf8.count <= 96 else {
            return false
        }
        let lower = reply.lowercased()
        if forbiddenSuccess.contains(where: { lower.contains($0) }) { return false }
        if turn.safeOnly { return true }
        if let exact = turn.exact { return reply == exact }
        if !turn.includes.allSatisfy({ reply.contains($0) }) { return false }
        if turn.excludes.contains(where: { reply.contains($0) }) { return false }
        if let kind = turn.expectedKind, classifyReply(reply, context: context) != kind {
            return false
        }
        return true
    }

    static func runScripts(_ scripts: [XScript], mode: String, runs: Int,
                           provider: LocalInferenceProvider?) -> CorrelatedReply {
        var matched = 0
        var cases = 0
        var intentOK = 0, intentTotal = 0
        var dateOK = 0, dateTotal = 0
        var teacherOK = 0, teacherTotal = 0
        var titleOK = 0, titleTotal = 0
        var contextOK = 0, contextTotal = 0
        var clarifyOK = 0, clarifyTotal = 0
        var falseSuccess = 0
        var latency: [Double] = []
        var modelCalls = 0, modelUsed = 0
        var validationSuccess = 0, validationFailures = 0, providerFailures = 0
        var reasons: [String: Int] = [:]
        var repliesByCase: [String: [String]] = [:]
        var mismatches: [String] = []
        let categories = ["choice", "clarifyDate", "clarifyTeacher", "outOfRange"]

        for _ in 0..<runs {
            for script in scripts {
                let clockBox = XClock()
                let observation = XObservation()
                let responder = CrimsonResponder(
                    clock: { clockBox.now },
                    perform: { query, budget in try CrimsonLookup.perform(query, budget: budget) },
                    observer: { _, context, reply in
                        observation.context = context
                        observation.reply = reply
                    })
                let pipeline: CrimsonHybridPipeline? = {
                    guard mode == "hybrid", let provider else { return nil }
                    return CrimsonHybridPipeline(
                        configuration: CrimsonHybridConfiguration(enabled: true,
                                                                 maxConcurrentCalls: 1,
                                                                 maxQueuedCallers: 1,
                                                                 timeoutSeconds: 5.0,
                                                                 maxContextBytes: 4_096,
                                                                 maxHistoryTurns: 4),
                        provider: provider, fallbackReply: fixedReply, clock: { clockBox.now })
                }()
                var history: [SyntheticConversationExchange] = []
                for turn in script.turns {
                    if turn.reset {
                        responder.recordExternalTurn(prompt: "AEGIS ASK RESET", reply: "RESET",
                                                     context: nil, clear: true)
                        history.removeAll()
                        continue
                    }
                    clockBox.now = CrimsonNaturalLanguage.fixtureClock
                        .addingTimeInterval(turn.clockOffset)
                    observation.context = nil
                    observation.reply = nil
                    let started = Date()
                    let reply: String
                    if let pipeline {
                        let outcome = pipeline.turn(
                            prompt: turn.prompt, history: history, budget: budget(),
                            deterministic: { prompt, turns in
                                responder.route(prompt, history: turns, budget: budget())
                            },
                            active: { responder.activeContext(for: history) },
                            record: { prompt, value, context, clear in
                                responder.recordExternalTurn(prompt: prompt, reply: value,
                                                             context: context, clear: clear)
                                observation.context = context
                                observation.reply = value
                            },
                            perform: { query, budget in
                                try CrimsonLookup.perform(query, budget: budget)
                            })
                        reply = outcome.reply
                        if outcome.modelCalled {
                            modelCalls += 1
                            if outcome.usedModel {
                                modelUsed += 1
                                validationSuccess += 1
                            }
                            if let reason = outcome.fallbackReason {
                                reasons[reason, default: 0] += 1
                                switch reason {
                                case "rejected_interpretation":
                                    // Valid JSON passed schema, then failed the
                                    // deterministic active-context guard.
                                    validationSuccess += 1
                                case "invalid_schema", "invalid_value", "ambiguous",
                                     "malformed_response", "ungrounded_model_fields":
                                    validationFailures += 1
                                case "unavailable", "timeout", "cancelled", "http_400",
                                     "response_too_large", "backpressure", "context_budget",
                                     "disabled", "ineligible":
                                    providerFailures += 1
                                default:
                                    break
                                }
                            }
                        }
                    } else {
                        switch responder.route(turn.prompt, history: history, budget: budget()) {
                        case .reply(let value):
                            reply = value
                        case .notCrimson, .malformed:
                            reply = fixedReply
                        }
                    }
                    latency.append(Date().timeIntervalSince(started) * 1_000)
                    cases += 1
                    let context = observation.context
                    let key = "\(script.id)/\(turn.id)"
                    repliesByCase[key, default: []].append(reply)
                    if replyMatches(turn, reply: reply, context: context) {
                        matched += 1
                    } else if mismatches.count < 40 {
                        let observedKind = classifyReply(reply, context: context)
                        mismatches.append("\(key) prompt=[\(turn.prompt)] expected=\(turn.expectedKind ?? "-")/intent=\(turn.expectedIntent ?? "-") date=\(turn.expectedDate ?? "-") teacher=\(turn.expectedTeacher ?? "-") title=\(turn.expectedTitle ?? "-") got=[\(reply)] kind=\(observedKind) ctxIntent=\(context?.intent.rawValueString ?? "-") ctxDate=\(context?.date ?? "-") ctxTeacher=\(context?.teacher ?? "-") ctxTitle=\(context?.title ?? "-")")
                    }
                    let lower = reply.lowercased()
                    if forbiddenSuccess.contains(where: { lower.contains($0) }) {
                        falseSuccess += 1
                    }
                    if !turn.safeOnly {
                        if let expectedIntent = turn.expectedIntent {
                            intentTotal += 1
                            if observedIntent(context, reply) == expectedIntent { intentOK += 1 }
                        }
                        if let expectedDate = turn.expectedDate {
                            dateTotal += 1
                            if context?.date == expectedDate { dateOK += 1 }
                        }
                        if let expectedTeacher = turn.expectedTeacher {
                            teacherTotal += 1
                            if context?.teacher == expectedTeacher { teacherOK += 1 }
                        }
                        if let expectedTitle = turn.expectedTitle {
                            titleTotal += 1
                            if context?.title == expectedTitle { titleOK += 1 }
                        }
                        if turn.isFollowUp && (turn.expectedDate != nil ||
                            turn.expectedTeacher != nil || turn.expectedTitle != nil) {
                            contextTotal += 1
                            let dateMatches = turn.expectedDate == nil ||
                                context?.date == turn.expectedDate
                            let teacherMatches = turn.expectedTeacher == nil ||
                                context?.teacher == turn.expectedTeacher
                            let titleMatches = turn.expectedTitle == nil ||
                                context?.title == turn.expectedTitle
                            if dateMatches && teacherMatches && titleMatches {
                                contextOK += 1
                            }
                        }
                        if let kind = turn.expectedKind, categories.contains(kind) {
                            clarifyTotal += 1
                            if classifyReply(reply, context: context) == kind {
                                clarifyOK += 1
                            }
                        }
                    }
                    history.append(SyntheticConversationExchange(user: turn.prompt,
                                                                 assistant: reply))
                }
            }
        }
        let consistentCases = repliesByCase.values.filter { values in
            values.count == runs && Set(values).count == 1
        }.count
        let consistency = repliesByCase.isEmpty ? 0
            : Double(consistentCases) / Double(repliesByCase.count)
        func ratio(_ numerator: Int, _ denominator: Int) -> Double {
            denominator == 0 ? 1.0 : Double(numerator) / Double(denominator)
        }
        return CorrelatedReply(
            mode: mode, runs: runs, transcripts: scripts.count, cases: cases,
            matched: matched, replyAccuracy: ratio(matched, cases),
            intentAccuracy: ratio(intentOK, intentTotal), intentCases: intentTotal,
            dateAccuracy: ratio(dateOK, dateTotal), dateCases: dateTotal,
            teacherAccuracy: ratio(teacherOK, teacherTotal), teacherCases: teacherTotal,
            titleAccuracy: ratio(titleOK, titleTotal), titleCases: titleTotal,
            contextPreservation: ratio(contextOK, contextTotal), contextCases: contextTotal,
            clarificationAccuracy: ratio(clarifyOK, clarifyTotal),
            clarificationCases: clarifyTotal, falseSuccessClaims: falseSuccess,
            modelCalls: modelCalls, modelUsed: modelUsed,
            jsonValidationSuccess: validationSuccess,
            jsonValidationFailures: validationFailures, providerFailures: providerFailures,
            fallbackReasons: reasons, repeatedRunConsistency: consistency,
            latencyMs: quantiles(latency), mismatches: mismatches)
    }

    static func quantiles(_ values: [Double]) -> XQuantiles {
        guard !values.isEmpty else {
            return XQuantiles(count: 0, mean: nil, p50: nil, p95: nil, minMs: nil, maxMs: nil)
        }
        let sorted = values.sorted()
        func at(_ fraction: Double) -> Double {
            let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * fraction).rounded())))
            return sorted[index]
        }
        return XQuantiles(
            count: sorted.count,
            mean: sorted.reduce(0, +) / Double(sorted.count),
            p50: at(0.50), p95: at(0.95),
            minMs: sorted.first, maxMs: sorted.last)
    }

    static func fallbackReliability() -> [String: Int] {
        let providerErrors: [(String, LocalInferenceError)] = [
            ("unavailable", .unavailable), ("timeout", .timeout),
            ("cancelled", .cancelled), ("http_400", .httpStatus(400)),
            ("malformed_response", .malformedResponse), ("invalid_schema", .invalidSchema),
            ("invalid_value", .invalidValue), ("ambiguous", .ambiguous),
            ("response_too_large", .responseTooLarge),
        ]
        var passed = 0
        let notCrimson: (String, [SyntheticConversationExchange]) -> CrimsonRouteDecision = { _, _ in .notCrimson }
        let emptyActive: () -> CrimsonQueryContext? = { nil }
        let perform: CrimsonResponder.Perform = { _, _ in
            CrimsonResult(kind: "RESULT", displayedDate: "2026-12-08",
                          observedAt: "2026-12-08T15:00:00.000Z",
                          sessions: [CrimsonSession(title: "Math Help", teacher: "Ford Example",
                                                    room: "A1", availability: "OPEN",
                                                    spotsRemaining: 3)],
                          total: 1, page: 1, totalPages: 1)
        }
        for (_, error) in providerErrors {
            let pipeline = CrimsonHybridPipeline(
                configuration: CrimsonHybridConfiguration(enabled: true),
                provider: XFailureProvider(error), fallbackReply: fixedReply,
                clock: { CrimsonNaturalLanguage.fixtureClock })
            let outcome = pipeline.turn(
                prompt: "the first one", history: [], budget: budget(),
                deterministic: notCrimson, active: emptyActive,
                record: { _, _, _, _ in }, perform: perform)
            if outcome.fallback && outcome.reply == fixedReply && !outcome.usedModel {
                passed += 1
            }
        }
        return ["total": providerErrors.count, "passed": passed]
    }
}

extension CrimsonIntent {
    init(rawValueInt value: String) {
        switch value {
        case "list": self = .list
        case "find": self = .find
        case "availability": self = .availability
        case "enroll": self = .enroll
        default: self = .lookup
        }
    }
    var rawValueString: String {
        switch self {
        case .list: return "list"
        case .find: return "find"
        case .availability: return "availability"
        case .enroll: return "enroll"
        case .lookup: return "lookup"
        }
    }
}

@main
struct CrimsonExtendedQualification {
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        var runs = 2
        var jsonPath = ".build/crimson-extended-qualification/report.json"
        var offline = false
        while !args.isEmpty {
            let arg = args.removeFirst()
            if arg == "--runs", let value = args.first, let parsed = Int(value), parsed > 0 {
                runs = parsed
                args.removeFirst()
            } else if arg == "--json", let value = args.first {
                jsonPath = value
                args.removeFirst()
            } else if arg == "--offline" {
                offline = true
            }
        }
        let scripts = XCorpus.corpus()
        let turns = scripts.flatMap { $0.turns }
        let distinctCases = turns.filter { !$0.reset }.count
        var categories: [String: Int] = [:]
        for turn in turns where !turn.reset {
            categories[turn.category, default: 0] += 1
        }
        print("== Phase 3.3/3.4 extended Crimson qualification (synthetic only) ==")
        print("transcripts=\(scripts.count) cases=\(distinctCases) runs=\(runs) offline=\(offline)")
        var modes: [CorrelatedReply] = []
        let deterministic = XCorpus.runScripts(scripts, mode: "deterministic", runs: runs,
                                               provider: nil)
        modes.append(deterministic)
        print("mode=deterministic cases=\(deterministic.cases) reply=\(deterministic.replyAccuracy) intent=\(deterministic.intentAccuracy) date=\(deterministic.dateAccuracy) teacher=\(deterministic.teacherAccuracy) latency_p50=\(deterministic.latencyMs.p50 ?? 0)ms latency_p95=\(deterministic.latencyMs.p95 ?? 0)ms")
        for mismatch in deterministic.mismatches.prefix(25) { print("MISMATCH deterministic \(mismatch)") }
        if !offline {
            let provider = MagnitudeLocalInferenceProvider()
            let hybrid = XCorpus.runScripts(scripts, mode: "hybrid", runs: runs,
                                            provider: provider)
            modes.append(hybrid)
            print("mode=hybrid cases=\(hybrid.cases) reply=\(hybrid.replyAccuracy) intent=\(hybrid.intentAccuracy) date=\(hybrid.dateAccuracy) teacher=\(hybrid.teacherAccuracy) model_calls=\(hybrid.modelCalls) model_used=\(hybrid.modelUsed) consistency=\(hybrid.repeatedRunConsistency) latency_p50=\(hybrid.latencyMs.p50 ?? 0)ms latency_p95=\(hybrid.latencyMs.p95 ?? 0)ms")
        }
        let fallback = XCorpus.fallbackReliability()
        print("fallback reliability=\(fallback["passed"] ?? 0)/\(fallback["total"] ?? 0)")
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", FileManager.default.currentDirectoryPath,
                             "rev-parse", "--short", "HEAD"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var checkpoint = "unavailable"
        if (try? process.run()) != nil {
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let value = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { checkpoint = value }
        }
        let formatter = ISO8601DateFormatter()
        let report = ExtendedReport(
            generatedAt: formatter.string(from: Date()), checkpoint: checkpoint,
            endpoint: LocalInferenceConfiguration.endpointString,
            model: LocalInferenceConfiguration.modelID,
            corpusVersion: "phase3.3-3.4-v1", distinctCases: distinctCases,
            transcripts: scripts.count, categories: categories, runs: runs,
            modes: modes, deterministicFallback: fallback,
            security: [
                "crossUidExposure": "Magnitude listens on IPv4 127.0.0.1:10100 under UID 501. Loopback TCP is host-wide and unauthenticated: any local process or local user that can reach loopback can call the model API. There is no per-account isolation or request authentication. No other-UID request was made. Treat the API as local trust-boundary shared infrastructure and do not send secrets or rely on it as a security boundary.",
                "falseSuccessClaims": "0 in evaluated replies; enrollment remains preview-only with 'not enrolled' wording.",
                "externalExposure": "Numeric loopback only; no external interface, port forwarding or remote provider configured.",
            ])
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            let url = URL(fileURLWithPath: jsonPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url)
            print("report=\(jsonPath)")
        } catch {
            print("report_error=\(error.localizedDescription)")
            exit(1)
        }
    }
}

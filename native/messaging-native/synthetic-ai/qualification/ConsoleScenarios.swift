import Foundation

struct ScenarioDefinition {
    enum Coverage: String {
        case console = "console"
        case signedSuite = "signed-suite"
        case parserSuite = "parser-suite"
        case routeSuite = "route-suite"
    }

    let id: String
    let title: String
    let coverage: Coverage
    let note: String
}

struct ScenarioResult {
    let id: String
    let title: String
    let expected: String
    let actual: String
    let passed: Bool
    let categories: String
    let cleanup: Bool
}

private final class LookupCounter {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

/// Curated offline scenarios. Console scenarios execute real route assertions.
/// Other scenarios name the existing suite that covers them and are never
/// reported as passed by this console.
enum ConsoleScenarios {
    static let sender = "+16125550123"
    static let askPrefix = "AEGIS ASK "

    static let definitions: [ScenarioDefinition] = [
        ScenarioDefinition(id: "01", title: "Normal PING", coverage: .console, note: "Fixed reply, no inference."),
        ScenarioDefinition(id: "02", title: "Normal ASK", coverage: .console, note: "One simulated reply."),
        ScenarioDefinition(id: "03", title: "Conversational recall", coverage: .console, note: "Recall from committed context."),
        ScenarioDefinition(id: "04", title: "Explicit memory reset", coverage: .console, note: "Clears committed context."),
        ScenarioDefinition(id: "05", title: "Replay refusal", coverage: .console, note: "Duplicate identifier refused."),
        ScenarioDefinition(id: "06", title: "Unauthorized sender", coverage: .console, note: "Refused before inference."),
        ScenarioDefinition(id: "07", title: "Malformed input", coverage: .console, note: "Reserved markers refused."),
        ScenarioDefinition(id: "08", title: "Empty prompt", coverage: .console, note: "Empty ASK refused."),
        ScenarioDefinition(id: "09", title: "Oversized prompt", coverage: .console, note: "1024-byte prompt cap."),
        ScenarioDefinition(id: "10", title: "Invalid UTF-8 boundary", coverage: .routeSuite, note: "Swift strings are valid UTF-8. The signed IPC suite covers malformed frames."),
        ScenarioDefinition(id: "11", title: "Oversized reply", coverage: .console, note: "97-byte reply refused."),
        ScenarioDefinition(id: "12", title: "Model unavailable", coverage: .console, note: "Provider failure fixture."),
        ScenarioDefinition(id: "13", title: "Generation timeout", coverage: .signedSuite, note: "Needs the signed generation deadline fixture."),
        ScenarioDefinition(id: "14", title: "Authentication refusal", coverage: .signedSuite, note: "Needs the signed handler and guardian."),
        ScenarioDefinition(id: "15", title: "Cleanup failure", coverage: .signedSuite, note: "Needs the signed guardian fixture."),
        ScenarioDefinition(id: "16", title: "Inference and cleanup failure", coverage: .signedSuite, note: "Dual failure and retirement."),
        ScenarioDefinition(id: "17", title: "Invalid pressure reading", coverage: .signedSuite, note: "Needs the signed pressure fixture."),
        ScenarioDefinition(id: "18", title: "Critical memory pressure", coverage: .signedSuite, note: "Needs the signed pressure fixture."),
        ScenarioDefinition(id: "19", title: "Multiple exchanges", coverage: .console, note: "Five inputs retain four exchanges."),
        ScenarioDefinition(id: "20", title: "Context eviction", coverage: .console, note: "Byte budget evicts the oldest exchange."),
        ScenarioDefinition(id: "21", title: "Reset during pending response", coverage: .console, note: "Delayed provider and immediate reset."),
        ScenarioDefinition(id: "22", title: "Late response suppression", coverage: .routeSuite, note: "The route suite covers a late callback after reset."),
        ScenarioDefinition(id: "23", title: "Repeated reset", coverage: .console, note: "Three resets stay safe."),
        ScenarioDefinition(id: "24", title: "Empty diagnostic log", coverage: .parserSuite, note: "Readiness report refuses empty evidence."),
        ScenarioDefinition(id: "25", title: "Malformed diagnostic log", coverage: .parserSuite, note: "Readiness verdict stays negative."),
        ScenarioDefinition(id: "26", title: "Incomplete diagnostic pairing", coverage: .parserSuite, note: "Missing timing record is rejected."),
        ScenarioDefinition(id: "27", title: "Recovery-required retirement", coverage: .signedSuite, note: "Dual failure retires the backend."),
        ScenarioDefinition(id: "28", title: "Clean session shutdown", coverage: .console, note: "Temporary ledger removed."),
        ScenarioDefinition(id: "29", title: "Independent sessions", coverage: .routeSuite, note: "The route suite covers isolation and durable replay."),
        ScenarioDefinition(id: "30", title: "Normal operation after refusal", coverage: .console, note: "A refused input does not block the next ASK."),
        ScenarioDefinition(id: "31", title: "Crimson typed lookup route", coverage: .console, note: "Typed lookup returns bounded rows; denied requests never reach lookup."),
        ScenarioDefinition(id: "32", title: "Crimson natural-language conversation", coverage: .console, note: "Raw natural-language turns, follow-ups, ambiguity, cancellation, stale data, denial and enrollment refusal."),
        ScenarioDefinition(id: "33", title: "Crimson casual phrasing matrix", coverage: .console, note: "52 raw conversational requests: casual dates, abbreviations, typos, honorifics, ambiguity, follow-ups, cancellations and enrollment previews."),
        ScenarioDefinition(id: "34", title: "Crimson context boundaries", coverage: .console, note: "Context isolation, expired selections, unrelated messages, replay, authorization and enrollment preview only."),
    ]

    static func definition(_ id: String) -> ScenarioDefinition? {
        definitions.first { $0.id == id || $0.id == "0\(id)" }
    }

    final class Capture {
        private let condition = NSCondition()
        private var events: [SyntheticMessagingRoute.Event] = []
        private var replies: [String] = []

        func record(_ event: SyntheticMessagingRoute.Event) {
            condition.lock()
            events.append(event)
            condition.broadcast()
            condition.unlock()
        }

        func send(_ recipient: String, _ body: String,
                  _ deadline: DispatchTime?) -> SyntheticMessagingRoute.Submission {
            condition.lock()
            replies.append(body)
            condition.unlock()
            return .submitted
        }

        func wait(for event: SyntheticMessagingRoute.Event, count: Int = 1,
                  timeout: Double = 6) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            condition.lock()
            defer { condition.unlock() }
            while events.filter({ $0 == event }).count < count {
                if !condition.wait(until: deadline) { return false }
            }
            return true
        }

        func has(_ event: SyntheticMessagingRoute.Event) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            return events.contains(event)
        }

        func count(_ event: SyntheticMessagingRoute.Event) -> Int {
            condition.lock()
            defer { condition.unlock() }
            return events.filter { $0 == event }.count
        }

        var replyCount: Int { condition.lock(); defer { condition.unlock() }; return replies.count }

        var replyList: [String] { condition.lock(); defer { condition.unlock() }; return replies }

        var eventNames: String {
            condition.lock()
            defer { condition.unlock() }
            return events.map(\.rawValue).joined(separator: ",")
        }
    }

    static func run(_ id: String) -> ScenarioResult? {
        guard let definition = definition(id), definition.coverage == .console else { return nil }
        var folderPath = ""
        var outcome: ScenarioResult?
        do {
            try SyntheticReplayFixture.withLedger { folder in
                folderPath = folder.path
                outcome = try execute(definition, folder: folder.path)
            }
        } catch {
            outcome = ScenarioResult(id: definition.id, title: definition.title,
                expected: "The scenario runs in a private ledger.", actual: "Fixture error.",
                passed: false, categories: "fixture", cleanup: false)
        }
        guard let result = outcome else { return nil }
        let removed = !FileManager.default.fileExists(atPath: folderPath)
        return ScenarioResult(id: result.id, title: result.title, expected: result.expected,
            actual: result.actual, passed: result.passed && removed,
            categories: result.categories, cleanup: removed)
    }

    private static func make(folder: String, provider: SimulatedProvider,
                             timeout: Int = 45_000) throws -> (SyntheticMessagingRoute, Capture) {
        let capture = Capture()
        let route = SyntheticMessagingRoute(approvedSender: sender,
            replay: try ProtectedState(folder: folder), askEnabled: true,
            timeoutMilliseconds: timeout,
            respond: { prompt, history, budget in
                try provider.respond(to: prompt, history: history, budget: budget)
            }, fakeSend: capture.send, record: capture.record)
        return (route, capture)
    }

    private static func send(_ route: SyntheticMessagingRoute, guid: String, body: String,
                             from address: String = sender) {
        route.receive(MessageCandidate(guid: guid, sender: address, service: "iMessage",
            fromMe: 0, chatCount: 1, participantCount: 1, chatIdentifier: address,
            participantMatches: true, body: body))
    }

    private static func ask(_ route: SyntheticMessagingRoute, guid: String, text: String) {
        send(route, guid: guid, body: askPrefix + text)
    }

    private static func result(_ definition: ScenarioDefinition, expected: String,
                               passed: Bool, actual: String, capture: Capture) -> ScenarioResult {
        ScenarioResult(id: definition.id, title: definition.title, expected: expected,
            actual: actual + " Events: \(capture.eventNames). Replies: \(capture.replyCount).",
            passed: passed, categories: capture.eventNames, cleanup: false)
    }

    private static func execute(_ definition: ScenarioDefinition,
                                folder: String) throws -> ScenarioResult {
        let fixture = SimulatedProviders.provider(id: "fixture")!

        switch definition.id {
        case "01":
            let (route, capture) = try make(folder: folder, provider: fixture)
            send(route, guid: "scenario-01", body: MessagePolicy.command)
            let ok = capture.wait(for: .pingSimulated) &&
                capture.replyList == [MessagePolicy.reply]
            return result(definition, expected: "One AEGIS ONLINE reply and no inference.",
                          passed: ok, actual: "PING completed.", capture: capture)
        case "02":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-02", text: "hello")
            let ok = capture.wait(for: .askSimulated) &&
                capture.replyList == ["Synthetic reply."]
            return result(definition, expected: "One simulated reply.",
                          passed: ok, actual: "ASK completed.", capture: capture)
        case "03":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-03-a", text: "Remember fixture phrase Aurora")
            _ = capture.wait(for: .askSimulated, count: 1)
            ask(route, guid: "scenario-03-b", text: "Recall the fixture phrase.")
            let ok = capture.wait(for: .askSimulated, count: 2) &&
                capture.replyList.last == "Aurora"
            return result(definition, expected: "The recall answer is Aurora.",
                          passed: ok, actual: "Recall returned the fixture phrase.", capture: capture)
        case "04":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-04-a", text: "Remember fixture phrase Aurora")
            _ = capture.wait(for: .askSimulated, count: 1)
            ask(route, guid: "scenario-04-b", text: "Recall the fixture phrase.")
            _ = capture.wait(for: .askSimulated, count: 2)
            send(route, guid: "scenario-04-reset", body: "AEGIS ASK RESET")
            let reset = capture.wait(for: .contextReset)
            let retained = route.committedHistory().count
            let ok = reset && retained == 0
            return result(definition, expected: "Committed context is empty after reset.",
                          passed: ok, actual: "Reset processed; retained \(retained) exchange(s).", capture: capture)
        case "05":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-05", text: "repeat me")
            _ = capture.wait(for: .askSimulated)
            ask(route, guid: "scenario-05", text: "repeat me")
            let ok = capture.wait(for: .duplicate) &&
                capture.replyCount == 1
            return result(definition, expected: "Duplicate refused with one reply total.",
                          passed: ok, actual: "Duplicate processed.", capture: capture)
        case "06":
            let (route, capture) = try make(folder: folder, provider: fixture)
            send(route, guid: "scenario-06", body: askPrefix + "hello",
                 from: "+16125550124")
            let ok = capture.wait(for: .unauthorized) && capture.replyCount == 0
            return result(definition, expected: "Unauthorized sender refused before inference.",
                          passed: ok, actual: "Wrong sender processed.", capture: capture)
        case "07":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-07", text: "reserved <|role|> marker")
            let ok = capture.wait(for: .malformed) && capture.replyCount == 0
            return result(definition, expected: "Reserved marker refused.",
                          passed: ok, actual: "Malformed input processed.", capture: capture)
        case "08":
            let (route, capture) = try make(folder: folder, provider: fixture)
            send(route, guid: "scenario-08", body: askPrefix)
            let ok = capture.wait(for: .malformed) && capture.replyCount == 0
            return result(definition, expected: "Empty prompt refused.",
                          passed: ok, actual: "Empty prompt processed.", capture: capture)
        case "09":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-09", text: String(repeating: "\u{e9}", count: 513))
            let ok = capture.wait(for: .malformed) && capture.replyCount == 0
            return result(definition, expected: "Prompt above 1024 bytes refused.",
                          passed: ok, actual: "Oversized prompt processed.", capture: capture)
        case "11":
            let (route, capture) = try make(folder: folder,
                                            provider: SimulatedProviders.provider(id: "oversized")!)
            ask(route, guid: "scenario-11", text: "oversized answer")
            let ok = capture.wait(for: .invalidReply) && capture.replyCount == 0
            return result(definition, expected: "97-byte reply refused with no send.",
                          passed: ok, actual: "Oversized reply processed.", capture: capture)
        case "12":
            let (route, capture) = try make(folder: folder,
                                            provider: SimulatedProviders.provider(id: "unavailable")!)
            ask(route, guid: "scenario-12", text: "provider unavailable")
            let ok = capture.wait(for: .mockFailed) && capture.replyCount == 0
            return result(definition, expected: "Provider failure with no send.",
                          passed: ok, actual: "Unavailable provider processed.", capture: capture)
        case "19":
            let (route, capture) = try make(folder: folder, provider: fixture)
            for (index, word) in ["one", "two", "three", "four", "five"].enumerated() {
                ask(route, guid: "scenario-19-\(index)", text: word)
                _ = capture.wait(for: .askSimulated, count: index + 1)
            }
            let history = route.committedHistory()
            let ok = history.count == SyntheticConversationContext.maxExchanges &&
                history.first?.user == "two" && history.last?.user == "five"
            return result(definition, expected: "Four exchanges retained, oldest evicted.",
                          passed: ok, actual: "Retained \(history.count) exchanges.", capture: capture)
        case "20":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-20-a", text: String(repeating: "a", count: 400))
            _ = capture.wait(for: .askSimulated, count: 1)
            ask(route, guid: "scenario-20-b", text: String(repeating: "b", count: 200))
            _ = capture.wait(for: .askSimulated, count: 2)
            let history = route.committedHistory()
            let ok = history.count == 1 && history.first?.user.hasPrefix("bbb") == true
            return result(definition, expected: "Byte budget evicts the older exchange.",
                          passed: ok, actual: "Retained \(history.count) exchange(s).", capture: capture)
        case "21":
            let (route, capture) = try make(folder: folder,
                                            provider: SimulatedProviders.provider(id: "delayed")!)
            ask(route, guid: "scenario-\(definition.id)-ask", text: "pending request")
            send(route, guid: "scenario-\(definition.id)-reset", body: "AEGIS ASK RESET")
            let reset = capture.wait(for: .contextReset)
            let late = capture.wait(for: .contextInvalidated)
            let retained = route.committedHistory().count
            let ok = reset && late && capture.replyCount == 0 && retained == 0
            return result(definition, expected: "Reset wins; the late callback commits nothing.",
                          passed: ok, actual: "Reset during pending processed; retained \(retained) exchange(s).", capture: capture)
        case "23":
            let (route, capture) = try make(folder: folder, provider: fixture)
            for index in 0..<3 {
                send(route, guid: "scenario-23-\(index)", body: "AEGIS ASK RESET")
            }
            let ok = capture.wait(for: .contextReset) &&
                capture.count(.contextReset) == 3 && capture.replyCount == 0 &&
                route.committedHistory().isEmpty
            return result(definition, expected: "Three resets, no reply, empty context.",
                          passed: ok, actual: "Repeated reset processed.", capture: capture)
        case "28":
            let (route, capture) = try make(folder: folder, provider: fixture)
            send(route, guid: "scenario-28", body: MessagePolicy.command)
            let ok = capture.wait(for: .pingSimulated) &&
                FileManager.default.fileExists(atPath: folder)
            return result(definition, expected: "A usable ledger that is removed after the session.",
                          passed: ok, actual: "Session ledger exists.", capture: capture)
        case "30":
            let (route, capture) = try make(folder: folder, provider: fixture)
            ask(route, guid: "scenario-30-bad", text: "reserved <|role|> marker")
            let refused = capture.wait(for: .malformed)
            ask(route, guid: "scenario-30-good", text: "hello")
            let ok = refused && capture.wait(for: .askSimulated) &&
                capture.replyCount == 1
            return result(definition, expected: "A valid ASK succeeds after a refusal.",
                          passed: ok, actual: "Refusal then success processed.", capture: capture)
        case "31":
            let capture = Capture()
            let counter = LookupCounter()
            let responder = CrimsonResponder(perform: { query, budget in
                counter.increment()
                return try CrimsonLookup.perform(query, budget: budget)
            })
            let fixed = SimulatedProviders.provider(id: "fixed")!
            let route = SyntheticMessagingRoute(approvedSender: sender,
                replay: try ProtectedState(folder: folder), askEnabled: true,
                respond: { prompt, history, budget in
                    switch responder.route(prompt, history: history, budget: budget) {
                    case .notCrimson:
                        return try fixed.respond(to: prompt, history: history, budget: budget)
                    case .malformed:
                        throw CrimsonLookupError.malformedRequest
                    case .reply(let reply):
                        return reply
                    }
                }, fakeSend: capture.send, record: capture.record)
            send(route, guid: "crimson-1",
                 body: askPrefix + "CRIMSON 2026-12-08 teacher=Grace title=Math Help")
            _ = capture.wait(for: .askSimulated, count: 1)
            send(route, guid: "crimson-2", body: askPrefix + "CRIMSON 2026-12-08 teacher=Lee")
            _ = capture.wait(for: .askSimulated, count: 2)
            let firstReplies = capture.replyList
            let repliesOK = firstReplies.count == 2 &&
                firstReplies[0].contains("Math Help") && firstReplies[0].contains("Grace Example") &&
                firstReplies[0].contains("room F12") && firstReplies[0].contains("7 open spots") &&
                firstReplies[1].contains("Study Hall") && firstReplies[1].contains("room unknown") &&
                firstReplies[1].contains("unknown") &&
                !firstReplies.contains { $0.contains("Synthetic reply.") }
            let baseline = counter.value
            let body = askPrefix + "CRIMSON 2026-12-08 teacher=Grace title=Math Help"
            send(route, guid: "crimson-unauthorized", body: body, from: "+16125550124")
            route.receive(MessageCandidate(guid: "crimson-group", sender: sender,
                service: "iMessage", fromMe: 0, chatCount: 1, participantCount: 2,
                chatIdentifier: sender, participantMatches: true, body: body))
            route.receive(MessageCandidate(guid: "crimson-self", sender: sender,
                service: "iMessage", fromMe: 1, chatCount: 1, participantCount: 1,
                chatIdentifier: sender, participantMatches: true, body: body))
            send(route, guid: "crimson-1", body: body)
            ask(route, guid: "crimson-bad-date", text: "CRIMSON 2026-13-40")
            _ = capture.wait(for: .mockFailed, count: 1)
            ask(route, guid: "crimson-unknown-field", text: "CRIMSON 2026-12-08 room=F12")
            _ = capture.wait(for: .mockFailed, count: 2)
            let denied = capture.count(.unauthorized) == 3 &&
                capture.count(.duplicate) == 1 && capture.count(.mockFailed) == 2 &&
                capture.replyCount == 2 && counter.value == baseline && baseline == 2
            let ok = repliesOK && denied
            return result(definition,
                          expected: "Two bounded Crimson rows; denied and malformed requests never reach lookup.",
                          passed: ok,
                          actual: "Replies: \(firstReplies.map { String($0.prefix(48)) }); lookups: \(counter.value).",
                          capture: capture)
        case "32":
            let capture = Capture()
            let counter = LookupCounter()
            let clock = CrimsonNaturalLanguage.fixtureClock
            let responder = CrimsonResponder(clock: { clock }, perform: { query, budget in
                counter.increment()
                return try CrimsonLookup.perform(query, budget: budget)
            })
            let fixed = SimulatedProviders.provider(id: "fixed")!
            let route = SyntheticMessagingRoute(approvedSender: sender,
                replay: try ProtectedState(folder: folder), askEnabled: true,
                naturalLanguage: { CrimsonNaturalLanguage.mayBeCrimson($0) },
                respond: { prompt, history, budget in
                    switch responder.route(prompt, history: history, budget: budget) {
                    case .notCrimson:
                        return try fixed.respond(to: prompt, history: history, budget: budget)
                    case .malformed:
                        throw CrimsonLookupError.malformedRequest
                    case .reply(let reply):
                        return reply
                    }
                }, fakeSend: capture.send, record: capture.record)
            func raw(_ guid: String, _ body: String, _ count: Int) {
                send(route, guid: guid, body: body)
                _ = capture.wait(for: .askSimulated, count: count, timeout: 5)
            }
            // Raw messages without AEGIS, ASK or CRIMSON prefixes.
            raw("nl-1", "Show me Rider's crimson sessions.", 1)
            raw("nl-2", "What about Thursday?", 2)
            raw("nl-3", "Who has crimson hour tomorrow?", 3)
            raw("nl-4", "The second one.", 4)
            raw("nl-5", "Show me Grace's crimson sessions today.", 5)
            raw("nl-6", "The second one.", 6)
            raw("nl-7", "Find me a quiet study hall.", 7)
            raw("nl-8", "The second one.", 8)
            raw("nl-9", "What about next week?", 9)
            raw("nl-10", "Never mind.", 10)
            // After cancellation, an ordinal falls back to the normal provider.
            raw("nl-11", "The second one.", 11)
            // Enrollment intent gets a simulated preview only, never a success claim.
            raw("nl-12", "Sign me up for Ford crimson hour.", 12)
            raw("nl-13", "Does Ford have any spots left?", 13)
            raw("nl-14", "crimson hour 2026-12-12", 14)
            let baseline = counter.value
            let replies = capture.replyList
            let expected = [
                "sim CRIMSON 1/1: Math Help with Rider Example, room unknown, full, 2026-12-08",
                "sim CRIMSON 2026-12-10: no matching sessions",
                "sim CRIMSON 1/2: Science Lab with Aurora Example, 2 open spots, 2026-12-09 (next page=2)",
                "sim CRIMSON 2/2: Math Help with Grace Example, room F12, 4 open spots, 2026-12-09",
                "sim CRIMSON 1/2: Math Help with Grace Example, room F12, 7 open spots, 2026-12-08 (next page=2)",
                "sim CRIMSON 2/2: Quiet Study with Grace Example, room unknown, open, count unknown, 2026-12-08",
                "sim CRIMSON: 2 matches; reply with an ordinal or never mind",
                "sim CRIMSON 2/2: Study Hall with Lee Example, room unknown, unknown, 2026-12-08",
                "sim CRIMSON: which date? Use today, tomorrow, a weekday, or YYYY-MM-DD",
                "sim CRIMSON: cancelled. Nothing was changed.",
                "Synthetic reply.",
                "sim CRIMSON preview (not enrolled): 2026-12-08, Robotics Lab with Ford Example, room A1, 3 open",
                "sim CRIMSON 1/1: Robotics Lab with Ford Example, room A1, 3 open spots, 2026-12-08",
                "sim CRIMSON 2026-12-12: stale data (observed 2026-12-12T15:00:00.000Z)",
            ]
            // Unauthorized and replayed senders must not reach lookup or send.
            send(route, guid: "nl-unauthorized", body: "Who has crimson hour tomorrow?",
                 from: "+16125550124")
            send(route, guid: "nl-3", body: "Who has crimson hour tomorrow?")
            _ = capture.wait(for: .duplicate, timeout: 3)
            let bounded = replies.allSatisfy {
                SyntheticConversationContext.validReply($0) && $0.utf8.count <= 96
            }
            let enrollment = replies.count > 11 ? replies[11] : ""
            let enrollmentOK = enrollment.contains("not enrolled") &&
                !enrollment.lowercased().contains("success") &&
                !enrollment.lowercased().contains("signed up")
            let ok = replies == expected && bounded && enrollmentOK &&
                capture.replyCount == expected.count &&
                capture.count(.unauthorized) == 1 && capture.count(.duplicate) == 1 &&
                baseline == 13 && counter.value == 13
            return result(definition,
                          expected: "Natural-language lookups, follow-ups, ambiguity, cancellation, stale data, denial and enrollment refusal each behave deterministically.",
                          passed: ok,
                          actual: "Replies \(replies.count), lookups \(counter.value), events \(capture.eventNames), mismatches \(zip(replies, expected).filter { $0 != $1 }.count).",
                          capture: capture)
        case "33":
            let capture = Capture()
            let counter = LookupCounter()
            let clock = CrimsonNaturalLanguage.fixtureClock
            let responder = CrimsonResponder(clock: { clock }, perform: { query, budget in
                counter.increment()
                return try CrimsonLookup.perform(query, budget: budget)
            })
            let fixed = SimulatedProviders.provider(id: "fixed")!
            let route = SyntheticMessagingRoute(approvedSender: sender,
                replay: try ProtectedState(folder: folder), askEnabled: true,
                naturalLanguage: { CrimsonNaturalLanguage.mayBeCrimson($0) },
                respond: { prompt, history, budget in
                    switch responder.route(prompt, history: history, budget: budget) {
                    case .notCrimson:
                        return try fixed.respond(to: prompt, history: history, budget: budget)
                    case .malformed:
                        throw CrimsonLookupError.malformedRequest
                    case .reply(let reply):
                        return reply
                    }
                }, fakeSend: capture.send, record: capture.record)
            var asks = 0
            var resets = 0
            func turn(_ guid: String, _ body: String) {
                asks += 1
                send(route, guid: guid, body: body)
                _ = capture.wait(for: .askSimulated, count: asks, timeout: 5)
            }
            func reset(_ guid: String) {
                resets += 1
                send(route, guid: guid, body: "AEGIS ASK RESET")
                _ = capture.wait(for: .contextReset, count: resets, timeout: 5)
            }
            // Shared request fixture with casual dates and follow-ups.
            for step in CrimsonConversationFixtures.scenario33Steps {
                if step.reset { reset(step.guid) } else { turn(step.guid, step.body) }
            }
            let expected = [
                "sim CRIMSON 2026-12-09: no matching sessions",
                "sim CRIMSON 2026-12-09: no matching sessions",
                "sim CRIMSON: no matching session to preview; not enrolled",
                "sim CRIMSON: cancelled. Nothing was changed.",
                "sim CRIMSON 1/1: Robotics Lab with Ford Example, room A1, 3 open spots, 2026-12-08",
                "sim CRIMSON 1/1: Robotics Lab with Ford Example, room A1, 3 open spots, 2026-12-08",
                "sim CRIMSON preview (not enrolled): 2026-12-08, Robotics Lab with Ford Example, room A1, 3 open",
                "sim CRIMSON: cancelled. Nothing was changed.",
                "Synthetic reply.",
                "sim CRIMSON 1/1: Study Hall with Lee Example, room unknown, unknown, 2026-12-08",
                "sim CRIMSON 1/1: Robotics Lab with Ford Example, room A1, 3 open spots, 2026-12-08",
                "sim CRIMSON: which teacher? Say one teacher or never mind",
                "sim CRIMSON 1/2: Math Help with Grace Example, room F12, 7 open spots, 2026-12-08 (next page=2)",
                "sim CRIMSON 2/2: Quiet Study with Grace Example, room unknown, open, count unknown, 2026-12-08",
                "sim CRIMSON preview (not enrolled): Quiet Study with Grace Example, 2026-12-08",
                "sim CRIMSON: cancelled. Nothing was changed.",
                "Synthetic reply.",
                "sim CRIMSON: 2 matches; reply with an ordinal or never mind",
                "sim CRIMSON: only 2 matches; choose 1-2 or never mind",
                "sim CRIMSON 2/2: Study Hall with Lee Example, room unknown, unknown, 2026-12-08",
                "sim CRIMSON 2026-12-10: no matching sessions",
                "sim CRIMSON 1/2: Quiet Study with Grace Example, open, count unknown, 2026-12-08 (next page=2)",
                "sim CRIMSON: which date? Use today, tomorrow, a weekday, or YYYY-MM-DD",
                "sim CRIMSON: cancelled. Nothing was changed.",
                "sim CRIMSON: 6 matches; reply with an ordinal or never mind",
                "sim CRIMSON 1/2: Math Help with Grace Example, room F12, 7 open spots, 2026-12-08 (next page=2)",
                "sim CRIMSON preview (not enrolled): 2026-12-08, Robotics Lab with Ford Example, room A1, 3 open",
                "sim CRIMSON: cancelled. Nothing was changed.",
                "sim CRIMSON 2026-12-09: no matching sessions",
                "sim CRIMSON 2026-12-08: no matching sessions",
                "sim CRIMSON 1/1: Science Lab with Aurora Example, room C3, 2 open spots, 2026-12-09",
                "sim CRIMSON 1/1: Science Lab with Aurora Example, room C3, 2 open spots, 2026-12-09",
                "sim CRIMSON 1/1: Science Lab with Aurora Example, room C3, 2 open spots, 2026-12-09",
                "sim CRIMSON 2026-12-12: stale data (observed 2026-12-12T15:00:00.000Z)",
                "sim CRIMSON: invalid date; use YYYY-MM-DD",
                "sim CRIMSON 1/1: 超長いタイトル🎓 Math Help Session With …, Grace Example, 2026-12-10",
                "sim CRIMSON 2026-12-11: no sessions listed (confirmed empty date)",
                "sim CRIMSON 2026-12-15: date not displayed (source 2026-12-08)",
                "sim CRIMSON 2026-11-30: date not displayed (source 2026-12-08)",
                "sim CRIMSON preview (not enrolled): 2026-12-08, Robotics Lab with Ford Example, room A1, 3 open",
                "sim CRIMSON: 2 matches; reply with an ordinal or never mind",
                "sim CRIMSON 2/2: Study Hall with Lee Example, room unknown, unknown, 2026-12-08",
                "sim CRIMSON 1/2: Quiet Study with Grace Example, open, count unknown, 2026-12-08 (next page=2)",
                "sim CRIMSON: only 2 matches; choose 1-2 or never mind",
                "sim CRIMSON: cancelled. Nothing was changed.",
                "Synthetic reply.",
                "sim CRIMSON 1/1: Math Help with Rider Example, room unknown, full, 2026-12-08",
                "sim CRIMSON 1/1: Retake with Smith Example, room B2, unavailable, 2026-12-08",
                "sim CRIMSON 2026-12-09: no matching sessions",
                "sim CRIMSON 1/1: Study Hall with Lee Example, room unknown, unknown, 2026-12-08",
                "sim CRIMSON 1/1: Study Hall with Lee Example, room unknown, unknown, 2026-12-08",
                "sim CRIMSON: cancelled. Nothing was changed.",
            ]
            let replies = capture.replyList
            let bounded = replies.allSatisfy {
                SyntheticConversationContext.validReply($0) && $0.utf8.count <= 96
            }
            let enrollmentSafe = replies.allSatisfy {
                !$0.lowercased().contains("enrolled successfully") &&
                    !$0.lowercased().contains("signed up") &&
                    !$0.lowercased().contains("success") &&
                    (!$0.contains("preview") || $0.contains("not enrolled"))
            }
            let mismatch = zip(replies, expected).enumerated().first {
                $0.element.0 != $0.element.1
            }.map { "\($0.offset + 1): \($0.element.0) != \($0.element.1)" } ?? "none"
            let ok = replies == expected && bounded && enrollmentSafe &&
                expected == CrimsonConversationFixtures.scenario33ExpectedReplies &&
                capture.replyCount == expected.count && resets == 6
            return result(definition,
                          expected: "52 conversational requests produce deterministic bounded replies and previews only.",
                          passed: ok,
                          actual: "Replies \(replies.count), lookups \(counter.value), resets \(resets), first mismatch \(mismatch).",
                          capture: capture)
        case "34":
            let capture = Capture()
            let counter = LookupCounter()
            let clock = CrimsonNaturalLanguage.fixtureClock
            let responder = CrimsonResponder(clock: { clock }, perform: { query, budget in
                counter.increment()
                return try CrimsonLookup.perform(query, budget: budget)
            })
            let fixed = SimulatedProviders.provider(id: "fixed")!
            let route = SyntheticMessagingRoute(approvedSender: sender,
                replay: try ProtectedState(folder: folder), askEnabled: true,
                naturalLanguage: { CrimsonNaturalLanguage.mayBeCrimson($0) },
                respond: { prompt, history, budget in
                    switch responder.route(prompt, history: history, budget: budget) {
                    case .notCrimson:
                        return try fixed.respond(to: prompt, history: history, budget: budget)
                    case .malformed:
                        throw CrimsonLookupError.malformedRequest
                    case .reply(let reply):
                        return reply
                    }
                }, fakeSend: capture.send, record: capture.record)
            var asks = 0
            func rawTurn(_ guid: String, _ body: String) {
                asks += 1
                send(route, guid: guid, body: body)
                _ = capture.wait(for: .askSimulated, count: asks, timeout: 5)
            }
            // Unrelated raw messages are ignored and never reach lookup.
            send(route, guid: "u1", body: "How are you today?")
            _ = capture.wait(for: .ignored, count: 1, timeout: 3)
            send(route, guid: "u2", body: "What time is lunch?")
            _ = capture.wait(for: .ignored, count: 2, timeout: 3)
            send(route, guid: "u3", body: "I want to sign up for the school play")
            _ = capture.wait(for: .ignored, count: 3, timeout: 3)
            send(route, guid: "u4", body: "What about dinner?")
            _ = capture.wait(for: .ignored, count: 4, timeout: 3)
            let unrelatedOK = capture.replyCount == 0 && counter.value == 0 &&
                capture.count(.ignored) == 4
            // A new query replaces the old selection; the old ordinal is refused.
            rawTurn("c1", "show me grace's crimson sessions today")
            rawTurn("c2", "show me rider's crimson sessions.")
            rawTurn("c3", "the second one")
            let replacedOK = capture.replyList[0].contains("1/2") &&
                capture.replyList[1].contains("Rider Example") &&
                capture.replyList[2].contains("only 1 match") && counter.value == 2
            // Reset clears the selection.
            send(route, guid: "c4", body: "AEGIS ASK RESET")
            _ = capture.wait(for: .contextReset, count: 1, timeout: 3)
            let resetHistoryEmpty = route.committedHistory().isEmpty
            rawTurn("c5", "the second one")
            let resetOK = resetHistoryEmpty && capture.replyList.last == "Synthetic reply." &&
                route.committedHistory().last?.user == "the second one"
            // A committed non-Crimson ASK reply clears the selection.
            rawTurn("c6", "show me grace's crimson sessions today")
            rawTurn("c7", "AEGIS ASK hello there")
            rawTurn("c8", "the second one")
            let unrelatedTurnOK = capture.replyList[5] == "Synthetic reply." &&
                capture.replyList[6] == "Synthetic reply."
            // Enrollment remains a preview only, with no success wording.
            rawTurn("c9", "show me grace's crimson sessions today")
            rawTurn("c10", "sign me up for the second one")
            rawTurn("c11", "sign me up")
            rawTurn("c12", "the first one")
            let previewOK = capture.replyList[8].contains("not enrolled") &&
                capture.replyList[9].contains("not enrolled") &&
                capture.replyList[10].contains("not enrolled") &&
                capture.replyList.allSatisfy {
                    !$0.lowercased().contains("enrolled successfully") &&
                        !$0.lowercased().contains("signed up") &&
                        !$0.lowercased().contains("success")
                } && counter.value == 7
            // Unauthorized sender and duplicate identifier are refused.
            let repliesBefore = capture.replyCount
            let lookupsBefore = counter.value
            send(route, guid: "c13", body: "Who has crimson hour tomorrow?",
                 from: "+16125550124")
            _ = capture.wait(for: .unauthorized, count: 1, timeout: 3)
            send(route, guid: "c14", body: "Who has crimson hour tomorrow?")
            _ = capture.wait(for: .askSimulated, count: asks + 1, timeout: 5)
            send(route, guid: "c14", body: "Who has crimson hour tomorrow?")
            _ = capture.wait(for: .duplicate, count: 1, timeout: 3)
            let denialOK = capture.count(.unauthorized) == 1 &&
                capture.count(.duplicate) == 1 &&
                capture.replyCount == repliesBefore + 1 &&
                counter.value == lookupsBefore + 1
            // A separate conversation route starts without any selection.
            var freshOK = true
            try SyntheticReplayFixture.withLedger { freshFolder in
                let freshCapture = Capture()
                let freshCounter = LookupCounter()
                let freshResponder = CrimsonResponder(clock: { clock }, perform: { query, budget in
                    freshCounter.increment()
                    return try CrimsonLookup.perform(query, budget: budget)
                })
                let freshRoute = SyntheticMessagingRoute(approvedSender: sender,
                    replay: try ProtectedState(folder: freshFolder.path), askEnabled: true,
                    naturalLanguage: { CrimsonNaturalLanguage.mayBeCrimson($0) },
                    respond: { prompt, history, budget in
                        switch freshResponder.route(prompt, history: history, budget: budget) {
                        case .notCrimson:
                            return try fixed.respond(to: prompt, history: history, budget: budget)
                        case .malformed:
                            throw CrimsonLookupError.malformedRequest
                        case .reply(let reply):
                            return reply
                        }
                    }, fakeSend: freshCapture.send, record: freshCapture.record)
                let bodies = ["the second one.", "how many spots", "sign me up", "actually nevermind"]
                for (index, body) in bodies.enumerated() {
                    send(freshRoute, guid: "fresh-\(index)", body: body)
                    _ = freshCapture.wait(for: .askSimulated, count: index + 1, timeout: 5)
                }
                freshOK = freshCapture.replyList == Array(repeating: "Synthetic reply.", count: 4) &&
                    freshCounter.value == 0 && freshRoute.committedHistory().count == 4
            }
            let ok = unrelatedOK && replacedOK && resetOK && unrelatedTurnOK &&
                previewOK && denialOK && freshOK
            return result(definition,
                          expected: "Context cannot leak, expired selections fail closed, unrelated messages stay generic and enrollment is preview only.",
                          passed: ok,
                          actual: "unrelated=\(unrelatedOK) replaced=\(replacedOK) reset=\(resetOK) turn=\(unrelatedTurnOK) preview=\(previewOK) denial=\(denialOK) fresh=\(freshOK) lookups=\(counter.value).",
                          capture: capture)
        default:
            return result(definition, expected: definition.note,
                          passed: false, actual: "No console assertion is defined.",
                          capture: Capture())
        }
    }
}

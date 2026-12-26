import Darwin
import Foundation
import SQLite3

// Phase 4.0B candidate-level checks. These run inside the signed candidate
// listener from "/" and exercise the real PilotCrimson responder through the
// real SyntheticMessagingRoute with a mock reply transport. Only temporary,
// same-account synthetic snapshots and replay ledgers are used. No portal,
// Messages database, model, network, credential or live delivery is touched.

enum PilotCandidateError: Error {
    case failed(String)
}

private enum CandidateFailure: Error {
    case failed(String)
}

let candidateSender = "+16125550123"

final class CandidateCapture {
    typealias Event = SyntheticMessagingRoute.Event
    private let lock = NSLock()
    private let signal = DispatchSemaphore(value: 0)
    private var eventList: [Event] = []
    private var sendList: [(recipient: String, body: String)] = []

    var events: [Event] { lock.withLock { eventList } }
    var replies: [(recipient: String, body: String)] { lock.withLock { sendList } }

    func record(_ event: Event) {
        lock.withLock { eventList.append(event) }
        signal.signal()
    }

    func send(_ recipient: String, _ body: String, _ deadline: DispatchTime?) -> SyntheticMessagingRoute.Submission {
        lock.withLock { sendList.append((recipient, body)) }
        return .submitted
    }

    func wait(for event: Event, count: Int = 1, timeoutSeconds: Int = 8) {
        let deadline = DispatchTime.now() + .seconds(timeoutSeconds)
        while events.filter({ $0 == event }).count < count {
            _ = signal.wait(timeout: deadline)
            if DispatchTime.now() >= deadline { break }
        }
    }
}

enum PilotCandidateQualification {
    static func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw CandidateFailure.failed(name) }
        print("PASS: \(name)")
    }

    static func message(_ guid: String, _ body: String, sender: String = candidateSender) -> MessageCandidate {
        MessageCandidate(guid: guid, sender: sender, service: "iMessage", fromMe: 0,
                         chatCount: 1, participantCount: 1, chatIdentifier: sender,
                         participantMatches: true, body: body)
    }

    static func snapshotDocument(observedAt: Date, empty: Bool = false) -> (text: String, date: String, observedAt: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? TimeZone(identifier: "UTC")!
        let label = DateFormatter()
        label.calendar = calendar
        label.locale = Locale(identifier: "en_US_POSIX")
        label.timeZone = calendar.timeZone
        label.dateFormat = "EEE MMM d"
        let day = DateFormatter()
        day.calendar = calendar
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = calendar.timeZone
        day.dateFormat = "yyyy-MM-dd"
        let observed = CrimsonSnapshotClock.iso8601(observedAt)
        let rows = empty
            ? ""
            : #"[{"title":"Math Help","teacher":"Grace Example","room":"F12","availability":"OPEN","spotsRemaining":7}]"#
        let emptyField = empty ? #","empty":true"# : ""
        let text = """
            {"version":1,"state":"DASHBOARD","observedAt":"\(observed)","dashboard":{"dateLabel":"\(label.string(from: observedAt))","sessions":\(rows)\(emptyField)}}
            """
        return (text, day.string(from: observedAt), observed)
    }

    static func makeDirectory(_ parent: URL, _ name: String, mode: mode_t = 0o755) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: NSNumber(value: mode)])
        guard chmod(url.path, mode) == 0 else { throw CandidateFailure.failed("chmod directory") }
        return url
    }

    static func makeFile(_ directory: URL, _ name: String, _ contents: String,
                         mode: mode_t = 0o644) throws -> String {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8),
                                             attributes: [.posixPermissions: NSNumber(value: mode)]) else {
            throw CandidateFailure.failed("write \(name)")
        }
        guard chmod(url.path, mode) == 0 else { throw CandidateFailure.failed("chmod \(name)") }
        return url.path
    }

    static func sqlText(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    static func makeMessageDatabase(
        _ directory: URL,
        _ rows: [(guid: String, sender: String, service: String, fromMe: Int, text: String?, participants: Int)]
    ) throws -> String {
        let path = directory.appendingPathComponent("chat-" + UUID().uuidString + ".db").path
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let db = handle else {
            throw CandidateFailure.failed("open synthetic message database")
        }
        defer { sqlite3_close(db) }
        func exec(_ sql: String) throws {
            var message: UnsafeMutablePointer<CChar>?
            guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
                if let message { sqlite3_free(message) }
                throw CandidateFailure.failed("synthetic message database statement")
            }
        }
        try exec("""
            CREATE TABLE handle (id TEXT);
            CREATE TABLE message (
                guid TEXT,
                handle_id INTEGER,
                service TEXT,
                is_from_me INTEGER,
                text TEXT
            );
            CREATE TABLE chat (chat_identifier TEXT);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            """)
        var handles: [String: Int] = [:]
        var chats: [String: Int] = [:]
        var extraParticipants = Set<Int>()
        var nextHandle = 1
        var nextChat = 1
        var nextMessage = 1
        for row in rows {
            let handleID: Int
            if let existing = handles[row.sender] {
                handleID = existing
            } else {
                handleID = nextHandle
                nextHandle += 1
                handles[row.sender] = handleID
                try exec("INSERT INTO handle (ROWID, id) VALUES (\(handleID), '\(sqlText(row.sender))');")
            }
            let chatID: Int
            if let existing = chats[row.sender] {
                chatID = existing
            } else {
                chatID = nextChat
                nextChat += 1
                chats[row.sender] = chatID
                try exec("INSERT INTO chat (ROWID, chat_identifier) VALUES (\(chatID), '\(sqlText(row.sender))');")
                try exec("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (\(chatID), \(handleID));")
            }
            if row.participants > 1 && extraParticipants.insert(chatID).inserted {
                try exec("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (\(chatID), \(1000 + chatID));")
            }
            let messageID = nextMessage
            nextMessage += 1
            let text = row.text.map { "'\(sqlText($0))'" } ?? "NULL"
            try exec("INSERT INTO message (ROWID, guid, handle_id, service, is_from_me, text) VALUES (\(messageID), '\(sqlText(row.guid))', \(handleID), '\(sqlText(row.service))', \(row.fromMe), \(text));")
            try exec("INSERT INTO chat_message_join (chat_id, message_id) VALUES (\(chatID), \(messageID));")
        }
        return path
    }

    static func polledMessages(_ path: String, sender: String = candidateSender) throws -> [String: MessageCandidate] {
        let source = try CheckedMessageSource(path: path)
        let rows = try source.poll(after: 0, sender: sender)
        var result: [String: MessageCandidate] = [:]
        for (_, candidate) in rows {
            if let guid = candidate.guid { result[guid] = candidate }
        }
        return result
    }

    static func withRoute(_ crimson: PilotCrimson,
                          _ body: (SyntheticMessagingRoute, CandidateCapture) throws -> Void) throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = CandidateCapture()
            let route = SyntheticMessagingRoute(
                approvedSender: candidateSender,
                replay: try ProtectedState(folder: folder.path),
                askEnabled: true,
                naturalLanguage: crimson.admits,
                respond: { prompt, history, budget in
                    try crimson.respond(prompt, history: history, budget: budget)
                },
                fakeSend: capture.send,
                record: capture.record
            )
            try body(route, capture)
        }
    }

    static func run() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aegis-crimson-candidate-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try makeDirectory(root, "snapshot")
        let live = snapshotDocument(observedAt: Date())
        let livePath = try makeFile(directory, "snapshot.json", live.text)
        let livePolicy = CrimsonSnapshotPolicy(path: livePath)
        let flag = [CrimsonSnapshotFeature.enableVariable: "1"]
        let enabled = PilotCrimson(environment: flag, policy: livePolicy,
                                   killSwitch: "/none", probe: { _ in false })
        let disabled = PilotCrimson(environment: [:], policy: livePolicy,
                                    killSwitch: "/none", probe: { _ in false })

        // 13. The executable must resolve its resources from its own bundle,
        // not from a source checkout. stage.sh runs this selftest from "/".
        let modules = try CrimsonRuntimeResources.moduleDirectory()
        try check(modules.path.contains(".app/Contents/Resources/crimson-hour") &&
                  !modules.path.contains("/native/crimson-hour"),
                  "candidate resolves bundled modules, not repository modules")
        try check(FileManager.default.currentDirectoryPath == "/",
                  "candidate selftest runs outside the repository")

        // 1. Feature disabled.
        try check(!disabled.admits("Who has crimson hour today?"),
                  "feature disabled does not admit natural-language lookups")
        try withRoute(disabled) { route, capture in
            route.receive(message("disabled-structured", "AEGIS ASK CRIMSON \(live.date)"))
            capture.wait(for: .askSimulated)
            try check(capture.replies.count == 1 &&
                      capture.replies[0].body == PilotCrimson.disabledReply,
                      "feature disabled refuses structured lookup without a snapshot read")
            route.receive(message("disabled-natural", "Who has crimson hour today?"))
            try check(capture.events.last == .ignored,
                      "feature disabled ignores natural-language Crimson text")
        }

        // 2. Feature enabled with a valid synthetic snapshot.
        try check(enabled.admits("Who has crimson hour today?"),
                  "enabled feature admits natural-language Crimson text")
        try withRoute(enabled) { route, capture in
            route.receive(message("valid-natural", "AEGIS ASK Who has crimson hour today?"))
            capture.wait(for: .askSimulated)
            let reply = capture.replies.first?.body ?? ""
            try check(capture.replies.count == 1 && reply.hasPrefix("CRIMSON snapshot") &&
                      !reply.hasPrefix("sim CRIMSON") && reply.utf8.count <= 96,
                      "enabled snapshot route returns truthful bounded wording")
            route.receive(message("valid-structured", "AEGIS ASK CRIMSON \(live.date)"))
            capture.wait(for: .askSimulated, count: 2)
            let structured = capture.replies.last?.body ?? ""
            try check(capture.replies.count == 2 && structured.hasPrefix("CRIMSON snapshot") &&
                      structured.contains("Math Help"),
                      "structured ASK reaches the bundled snapshot provider")
        }

        // 3. Missing snapshot.
        let missingPolicy = CrimsonSnapshotPolicy(path: directory.appendingPathComponent("missing.json").path)
        try withRoute(PilotCrimson(environment: flag, policy: missingPolicy,
                                   killSwitch: "/none", probe: { _ in false })) { route, capture in
            route.receive(message("missing", "AEGIS ASK CRIMSON \(live.date)"))
            capture.wait(for: .askSimulated)
            try check(capture.replies.first?.body == "CRIMSON snapshot: provider unavailable",
                      "missing snapshot fails closed")
        }

        // 4. Stale snapshot.
        let stale = snapshotDocument(observedAt: Date().addingTimeInterval(-360))
        let stalePath = try makeFile(directory, "stale.json", stale.text)
        try withRoute(PilotCrimson(environment: flag, policy: CrimsonSnapshotPolicy(path: stalePath),
                                   killSwitch: "/none", probe: { _ in false })) { route, capture in
            route.receive(message("stale", "AEGIS ASK CRIMSON \(stale.date)"))
            capture.wait(for: .askSimulated)
            let reply = capture.replies.first?.body ?? ""
            try check(reply.hasPrefix("CRIMSON snapshot") && reply.contains("stale") &&
                      !reply.contains("Math Help"),
                      "stale snapshot returns stale without fabricated rows")
        }

        // 5. Future-dated snapshot.
        let future = snapshotDocument(observedAt: Date().addingTimeInterval(3_600))
        let futurePath = try makeFile(directory, "future.json", future.text)
        try withRoute(PilotCrimson(environment: flag, policy: CrimsonSnapshotPolicy(path: futurePath),
                                   killSwitch: "/none", probe: { _ in false })) { route, capture in
            route.receive(message("future", "AEGIS ASK CRIMSON \(future.date)"))
            capture.wait(for: .askSimulated)
            let reply = capture.replies.first?.body ?? ""
            try check(reply.hasPrefix("CRIMSON snapshot") && !reply.contains("Math Help") &&
                      !reply.contains("open"),
                      "future-dated snapshot fails closed")
        }

        // 6. Malformed snapshot.
        let malformedPath = try makeFile(directory, "malformed.json", "{not json")
        try withRoute(PilotCrimson(environment: flag, policy: CrimsonSnapshotPolicy(path: malformedPath),
                                   killSwitch: "/none", probe: { _ in false })) { route, capture in
            route.receive(message("malformed", "AEGIS ASK CRIMSON \(live.date)"))
            capture.wait(for: .askSimulated)
            try check(capture.replies.first?.body == "CRIMSON snapshot: provider unavailable",
                      "malformed snapshot fails closed")
        }

        // 7. Unauthorized sender.
        try withRoute(enabled) { route, capture in
            route.receive(message("unauthorized", "AEGIS ASK CRIMSON \(live.date)",
                                  sender: "+16125550124"))
            try check(capture.events.last == .unauthorized && capture.replies.isEmpty,
                      "unauthorized sender is refused before lookup")
        }

        // 8. Duplicate request.
        try withRoute(enabled) { route, capture in
            let duplicate = message("duplicate", "AEGIS ASK CRIMSON \(live.date)")
            route.receive(duplicate)
            capture.wait(for: .askSimulated)
            route.receive(duplicate)
            try check(capture.events.contains(.duplicate) && capture.replies.count == 1,
                      "duplicate request is refused before a second lookup or reply")
        }

        // 9. Unrelated message.
        try withRoute(enabled) { route, capture in
            route.receive(message("unrelated", "What is the weather?"))
            try check(capture.events.last == .ignored && capture.replies.isEmpty,
                      "unrelated message never triggers a lookup")
        }

        // 10. Kill switch active.
        let killed = PilotCrimson(environment: flag, policy: livePolicy,
                                  killSwitch: "/kill", probe: { _ in true })
        try check(!killed.admits("Who has crimson hour today?"),
                  "kill switch disables natural-language admission")
        try withRoute(killed) { route, capture in
            route.receive(message("killed", "AEGIS ASK CRIMSON \(live.date)"))
            capture.wait(for: .askSimulated)
            try check(capture.replies.first?.body == PilotCrimson.disabledReply,
                      "kill switch refuses the lookup")
        }

        // A kill switch created after startup must take effect without restart.
        var switchOn = false
        let dynamic = PilotCrimson(environment: flag, policy: livePolicy,
                                   killSwitch: "/dynamic-kill", probe: { _ in switchOn })
        try check(dynamic.admits("Who has crimson hour today?"),
                  "kill switch absent admits lookups")
        switchOn = true
        try check(!dynamic.admits("Who has crimson hour today?"),
                  "kill switch created after startup blocks admission")
        let dynamicReply = try dynamic.respond("CRIMSON \(live.date)", history: [],
            budget: SyntheticInferenceBudget(callerDeadline: DispatchTime.now() + .seconds(5)))
        try check(dynamicReply == PilotCrimson.disabledReply,
                  "kill switch created after startup blocks lookup")

        // 11. Tampered bundled resource.
        let tampered = try makeDirectory(root, "tampered")
        for file in CrimsonBridgePins.files {
            let data = try Data(contentsOf: modules.appendingPathComponent(file.name))
            _ = try makeFile(tampered, file.name, String(decoding: data, as: UTF8.self))
        }
        let target = tampered.appendingPathComponent("bridge.mjs")
        let handle = try FileHandle(forWritingTo: target)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        do {
            _ = try CrimsonRuntimeResources.stageModules(from: tampered)
            try check(false, "tampered bundled module is refused")
        } catch CrimsonResourceError.moduleIntegrityFailure {
            try check(true, "tampered bundled module is refused")
        }

        // 12. Missing bundled resource.
        let empty = try makeDirectory(root, "empty")
        do {
            _ = try CrimsonRuntimeResources.stageModules(from: empty)
            try check(false, "missing bundled module is refused")
        } catch {
            try check(true, "missing bundled module is refused")
        }

        // 14. Deadline or subprocess failure.
        let expired = SyntheticInferenceBudget(
            callerDeadline: DispatchTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds > 1_000_000
                ? DispatchTime.now().uptimeNanoseconds - 1_000_000 : 0))
        let expiredReply = try enabled.respond("CRIMSON \(live.date)", history: [], budget: expired)
        try check(expiredReply == "CRIMSON snapshot: provider unavailable",
                  "expired deadline fails closed")

        // 15. No inference invocation. A non-Crimson ASK gets a fixed refusal.
        try withRoute(enabled) { route, capture in
            route.receive(message("no-inference", "AEGIS ASK hello there"))
            capture.wait(for: .askSimulated)
            try check(capture.replies.first?.body == PilotCrimson.notCrimsonReply,
                      "non-Crimson ASK is not sent to an inference provider")
        }

        // 16. No enrollment execution. Enrollment wording stays a refusal.
        try withRoute(enabled) { route, capture in
            route.receive(message("no-enroll", "AEGIS ASK sign me up for crimson hour"))
            capture.wait(for: .askSimulated)
            let reply = capture.replies.first?.body ?? ""
            try check(reply.hasPrefix("CRIMSON snapshot") && reply.contains("not enrolled") &&
                      reply.utf8.count <= 96,
                      "enrollment wording never enrolls or fabricates success")
        }

        // A snapshot command must not silently fall back to fixture data.
        let invalidPath = try makeFile(directory, "badstate.json",
            #"{"version":1,"state":"PROVIDER_UNAVAILABLE","dashboard":{"dateLabel":"Tue Dec 8","sessions":[]}}"#)
        try withRoute(PilotCrimson(environment: flag, policy: CrimsonSnapshotPolicy(path: invalidPath),
                                   killSwitch: "/none", probe: { _ in false })) { route, capture in
            route.receive(message("invalid-state", "AEGIS ASK CRIMSON \(live.date)"))
            capture.wait(for: .askSimulated)
            let reply = capture.replies.first?.body ?? ""
            try check(reply.hasPrefix("CRIMSON snapshot") && reply.contains("invalid"),
                      "invalid snapshot content fails closed")
        }

        try runSQLDecodedRegressions(root: root, live: live, livePolicy: livePolicy,
                                     enabled: enabled, disabled: disabled)

        print("phase40b stage=candidate_selftest result=PASS")
    }

    static func runSQLDecodedRegressions(
        root: URL,
        live: (text: String, date: String, observedAt: String),
        livePolicy: CrimsonSnapshotPolicy,
        enabled: PilotCrimson,
        disabled: PilotCrimson
    ) throws {
        let directory = try makeDirectory(root, "sql-decoded")
        let rows: [(guid: String, sender: String, service: String, fromMe: Int, text: String?, participants: Int)] = [
            ("sql-structured", candidateSender, "iMessage", 0, "AEGIS ASK CRIMSON \(live.date)", 1),
            ("sql-natural-caron", candidateSender, "iMessage", 0, "Does Caron have Crimson tomorrow?", 1),
            ("sql-natural-ford", candidateSender, "iMessage", 0, "does ford have crimson tmrw", 1),
            ("sql-followup", candidateSender, "iMessage", 0, "how many spots", 1),
            ("sql-cancel", candidateSender, "iMessage", 0, "actually nvm", 1),
            ("sql-unrelated", candidateSender, "iMessage", 0, "What is the weather?", 1),
            ("sql-unauthorized-natural", "+16125550124", "iMessage", 0, "Does Caron have Crimson tomorrow?", 1),
            ("sql-malformed-structured", candidateSender, "iMessage", 0, "AEGIS ASK CRIMSON 2026-13-40", 1),
            ("sql-oversized", candidateSender, "iMessage", 0, "AEGIS ASK " + String(repeating: "a", count: 1_024), 1),
        ]
        let path = try makeMessageDatabase(directory, rows)
        let decoded = try polledMessages(path)
        try check(decoded["sql-natural-caron"]?.body == "Does Caron have Crimson tomorrow?",
                  "SQL decoding admits an authorized natural-language body")
        try check(decoded["sql-unrelated"]?.body == "What is the weather?",
                  "SQL decoding admits an unrelated authorized body for route filtering")
        try check(decoded["sql-unauthorized-natural"] == nil,
                  "SQL decoding excludes an unauthorized natural-language sender")
        try check(decoded["sql-oversized"]?.body == nil,
                  "SQL decoding withholds an oversized message body")

        try withRoute(enabled) { route, capture in
            func receive(_ guid: String) throws -> MessageCandidate {
                guard let candidate = decoded[guid] else {
                    throw CandidateFailure.failed("missing SQL row \(guid)")
                }
                route.receive(candidate)
                return candidate
            }
            _ = try receive("sql-structured")
            capture.wait(for: .askSimulated, count: 1)
            try check(capture.replies.count == 1 && capture.replies[0].body.contains("Math Help"),
                      "SQL-decoded structured ASK reaches the snapshot provider")

            _ = try receive("sql-natural-caron")
            capture.wait(for: .askSimulated, count: 2)
            let caronReply = capture.replies.last?.body ?? ""
            try check(capture.replies.count == 2 && caronReply.hasPrefix("CRIMSON snapshot") &&
                      caronReply.utf8.count <= 96,
                      "SQL-decoded natural-language request receives a bounded Crimson reply")

            let ford = try receive("sql-natural-ford")
            capture.wait(for: .askSimulated, count: 3)
            let fordReply = capture.replies.last?.body ?? ""
            try check(capture.replies.count == 3 && fordReply.hasPrefix("CRIMSON snapshot") &&
                      fordReply.utf8.count <= 96,
                      "SQL-decoded casual natural-language request receives a bounded Crimson reply")
            route.receive(ford)
            try check(capture.events.contains(.duplicate) && capture.replies.count == 3,
                      "SQL-decoded natural-language replay is refused")

            _ = try receive("sql-followup")
            capture.wait(for: .askSimulated, count: 4)
            let followReply = capture.replies.last?.body ?? ""
            try check(capture.replies.count == 4 && followReply.hasPrefix("CRIMSON snapshot") &&
                      followReply.utf8.count <= 96,
                      "SQL-decoded availability follow-up uses bounded context")

            _ = try receive("sql-cancel")
            capture.wait(for: .askSimulated, count: 5)
            let cancelReply = capture.replies.last?.body ?? ""
            try check(capture.replies.count == 5 &&
                      cancelReply == "CRIMSON snapshot: cancelled. Nothing was changed.",
                      "SQL-decoded actually nvm cancels the active context")

            _ = try receive("sql-unrelated")
            try check(capture.events.last == .ignored && capture.replies.count == 5,
                      "SQL-decoded unrelated message is ignored")

            _ = try receive("sql-malformed-structured")
            capture.wait(for: .askSimulated, count: 6)
            let malformedReply = capture.replies.last?.body ?? ""
            try check(capture.replies.count == 6 && malformedReply == PilotCrimson.malformedReply,
                      "SQL-decoded malformed structured command is refused")

            _ = try receive("sql-oversized")
            try check(capture.events.last == .malformed && capture.replies.count == 6,
                      "SQL-decoded oversized message is refused without a reply")

            route.receive(message("sql-unauthorized-direct", "Does Caron have Crimson tomorrow?",
                                  sender: "+16125550124"))
            try check(capture.events.last == .unauthorized && capture.replies.count == 6,
                      "unauthorized natural-language request is refused before lookup")
        }

        let gatedRows: [(guid: String, sender: String, service: String, fromMe: Int, text: String?, participants: Int)] = [
            ("sql-gated-structured", candidateSender, "iMessage", 0, "AEGIS ASK CRIMSON \(live.date)", 1),
            ("sql-gated-natural", candidateSender, "iMessage", 0, "Does Caron have Crimson tomorrow?", 1),
        ]
        let gatedPath = try makeMessageDatabase(directory, gatedRows)
        let gated = try polledMessages(gatedPath)
        let killed = PilotCrimson(environment: [CrimsonSnapshotFeature.enableVariable: "1"],
                                  policy: livePolicy, killSwitch: "/sql-kill", probe: { _ in true })
        for (name, crimson) in [("disabled feature", disabled), ("active kill switch", killed)] {
            try withRoute(crimson) { route, capture in
                guard let structured = gated["sql-gated-structured"],
                      let natural = gated["sql-gated-natural"] else {
                    throw CandidateFailure.failed("missing gated SQL row")
                }
                route.receive(structured)
                capture.wait(for: .askSimulated)
                try check(capture.replies.first?.body == PilotCrimson.disabledReply,
                          "SQL-decoded structured request is refused with \(name)")
                route.receive(natural)
                try check(capture.events.last == .ignored && capture.replies.count == 1,
                          "SQL-decoded natural-language request is ignored with \(name)")
            }
        }
    }
}

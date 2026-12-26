import Darwin
import Foundation

// Reusable, offline Crimson Hour typed lookup for the synthetic ASK path.
// It parses a strict request locally, calls only the fixed reviewed Node
// bridge module with bounded JSON over stdin/stdout, validates the typed
// response, and formats a one-line reply within the existing reply byte cap.
// No live portal, browser, Messages, network or model path is used.

struct CrimsonQuery: Equatable {
    let date: String
    let teacher: String?
    let title: String?
    let page: Int
    let titleAny: [String]?

    init(date: String, teacher: String? = nil, title: String? = nil,
         page: Int = 1, titleAny: [String]? = nil) {
        self.date = date
        self.teacher = teacher
        self.title = title
        self.page = page
        self.titleAny = titleAny
    }
}

enum CrimsonParseResult {
    case notStructured
    case malformed
    case query(CrimsonQuery)
}

enum CrimsonLookupError: Error {
    case malformedRequest
    case providerUnavailable
}

struct CrimsonSession: Decodable, Equatable {
    let title: String
    let teacher: String
    let room: String?
    let availability: String
    let spotsRemaining: Int?
}

struct CrimsonResult: Decodable, Equatable {
    let kind: String
    let displayedDate: String?
    let observedAt: String?
    let sessions: [CrimsonSession]
    let total: Int
    let page: Int
    let totalPages: Int
}

private struct CrimsonBridgeRequest: Encodable {
    let date: String
    let teacher: String?
    let title: String?
    let titleAny: [String]?
    let page: Int
}

private struct CrimsonBridgeEnvelope: Decodable {
    let ok: Bool
    let result: CrimsonResult?
    let error: String?
}

enum CrimsonRouteDecision {
    case notCrimson
    case reply(String)
    case malformed
}

struct CrimsonResponder {
    typealias Perform = (CrimsonQuery, SyntheticInferenceBudget) throws -> CrimsonResult

    typealias Observer = (String, CrimsonQueryContext?, String?) -> Void

    private let perform: Perform
    private let clock: () -> Date
    private let observer: Observer?
    private let replyMode: CrimsonReplyMode
    private let conversation = CrimsonConversation()

    init(clock: @escaping () -> Date = Date.init,
         source: CrimsonLookupSource = .simulated,
         perform: Perform? = nil,
         observer: Observer? = nil) {
        self.clock = clock
        self.replyMode = source.replyMode
        self.perform = perform ?? { query, budget in
            try CrimsonLookup.perform(query, budget: budget, source: source)
        }
        self.observer = observer
    }

    /// Read-only access for the experimental hybrid qualification harness.
    /// Production paths keep the conversation context private.
    func activeContext(for history: [SyntheticConversationExchange]) -> CrimsonQueryContext? {
        conversation.active(for: history, now: clock())
    }

    func recordExternalTurn(prompt: String, reply: String,
                            context: CrimsonQueryContext?, clear: Bool) {
        conversation.commit(prompt: prompt, reply: reply, context: context, clear: clear)
    }

    func route(_ prompt: String,
               history: [SyntheticConversationExchange],
               budget: SyntheticInferenceBudget) -> CrimsonRouteDecision {
        switch CrimsonLookup.parseStructured(prompt) {
        case .malformed:
            observer?(prompt, nil, nil)
            return .malformed
        case .query(let query):
            do {
                let result = try perform(query, budget)
                let reply = CrimsonLookup.formatReply(query: query, result: result,
                                                      mode: replyMode)
                guard SyntheticConversationContext.validReply(reply) else {
                    let fallback = CrimsonLookup.providerUnavailableReply(mode: replyMode)
                    observer?(prompt, nil, fallback)
                    return .reply(fallback)
                }
                let context = CrimsonQueryContext(date: query.date, teacher: query.teacher,
                    title: query.title, titleAny: query.titleAny, intent: .lookup,
                    total: result.total,
                    expiresAt: clock().addingTimeInterval(CrimsonNaturalLanguage.contextTTLSeconds))
                conversation.commit(prompt: prompt, reply: reply, context: context, clear: false)
                observer?(prompt, context, reply)
                return .reply(reply)
            } catch {
                let fallback = CrimsonLookup.providerUnavailableReply(mode: replyMode)
                observer?(prompt, nil, fallback)
                return .reply(fallback)
            }
        case .notStructured:
            var observed = false
            let decision = CrimsonNaturalLanguage.respond(prompt, history: history, budget: budget,
                clock: clock, perform: perform, conversation: conversation,
                replyMode: replyMode,
                observe: { context, reply in
                    observed = true
                    self.observer?(prompt, context, reply)
                })
            if !observed { self.observer?(prompt, nil, nil) }
            return decision
        }
    }
}

enum CrimsonLookup {
    static let nodeExecutable = "/usr/local/bin/node"
    static let outputLimit = 32_768
    static let bridgeTimeoutNanos: UInt64 = 2_000_000_000
    static let allowedAvailability: Set<String> = ["OPEN", "FULL", "UNAVAILABLE", "UNKNOWN"]

    // MARK: Parsing

    /// Strict structured command parser. `CRIMSON <date> ...` stays a typed
    /// command; other `CRIMSON ...` text is left for natural-language routing.
    static func parseStructured(_ prompt: String) -> CrimsonParseResult {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notStructured }
        let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let head = tokens.first else { return .notStructured }
        guard head.lowercased() == "crimson" else { return .notStructured }
        guard tokens.count >= 2 else { return .malformed }
        let second = tokens[1]
        let lowerSecond = second.lowercased()
        if ["enroll", "confirm", "sign", "signup"].contains(lowerSecond) { return .malformed }
        let dateLike = looksLikeDateToken(second) || second.contains("=")
        guard dateLike else { return .notStructured }
        let date = second
        guard isValidChicagoDate(date) else { return .malformed }

        var values: [String: String] = [:]
        var activeKey: String?
        var activeParts: [String] = []

        func finishField() -> Bool {
            guard let key = activeKey else { return true }
            let value = activeParts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            activeKey = nil
            activeParts = []
            guard !value.isEmpty else { return false }
            if key == "page" {
                let scalars = Array(value.unicodeScalars)
                guard (1...3).contains(scalars.count),
                      scalars.allSatisfy({ (48...57).contains($0.value) }),
                      let number = Int(value), (1...999).contains(number) else {
                    return false
                }
                values[key] = value
            } else {
                guard value.utf8.count <= SyntheticConversationContext.textBytes else { return false }
                values[key] = value
            }
            return true
        }

        for token in tokens.dropFirst(2) {
            if let equals = token.firstIndex(of: "=") {
                let key = String(token[..<equals])
                let inline = String(token[token.index(after: equals)...])
                guard ["teacher", "title", "page"].contains(key) else { return .malformed }
                guard values[key] == nil && activeKey != key else { return .malformed }
                if !finishField() { return .malformed }
                activeKey = key
                if !inline.isEmpty { activeParts.append(inline) }
            } else {
                guard activeKey != nil else { return .malformed }
                activeParts.append(token)
            }
        }
        guard finishField() else { return .malformed }
        let page = values["page"].flatMap(Int.init) ?? 1
        return .query(CrimsonQuery(date: date, teacher: values["teacher"],
                                   title: values["title"], page: page))
    }

    private static func looksLikeDateToken(_ token: String) -> Bool {
        let scalars = Array(token.unicodeScalars)
        guard !scalars.isEmpty else { return false }
        var hasDigit = false
        for scalar in scalars {
            if (48...57).contains(scalar.value) { hasDigit = true; continue }
            if scalar.value == 45 { continue }
            return false
        }
        return hasDigit
    }

    static func isValidChicagoDate(_ date: String) -> Bool {
        let scalars = Array(date.unicodeScalars)
        guard scalars.count == 10, scalars[4].value == 45, scalars[7].value == 45 else {
            return false
        }
        for (index, scalar) in scalars.enumerated() where index != 4 && index != 7 {
            guard (48...57).contains(scalar.value) else { return false }
        }
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
              let day = Int(parts[2]), (1...9999).contains(year) else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")
            ?? TimeZone(secondsFromGMT: -6 * 3_600) ?? TimeZone.current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let value = calendar.date(from: components) else { return false }
        let check = calendar.dateComponents([.year, .month, .day], from: value)
        return check.year == year && check.month == month && check.day == day
    }

    private static func isValidTimestamp(_ value: String) -> Bool {
        let pattern = #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?(?:Z|[+-]\d{2}:\d{2})$"#
        guard value.range(of: pattern, options: .regularExpression) != nil else { return false }
        guard isValidChicagoDate(String(value.prefix(10))) else { return false }
        let time = value.dropFirst(11)
        guard let hour = Int(time.prefix(2)),
              let minute = Int(time.dropFirst(3).prefix(2)),
              let second = Int(time.dropFirst(6).prefix(2)) else { return false }
        return hour <= 23 && minute <= 59 && second <= 59
    }

    // MARK: Reusable lookup entry

    /// Runs one validated query through the fixed local bridge and returns a
    /// typed result. All failures throw so the caller can fail closed.
    static func perform(_ query: CrimsonQuery,
                        budget: SyntheticInferenceBudget) throws -> CrimsonResult {
        try invokeBridge(query, budget: budget, source: .simulated)
    }

    /// Runs one validated query against the selected provider. The snapshot
    /// source reads a bounded, checked file and never supplies its own clock.
    static func perform(_ query: CrimsonQuery,
                        budget: SyntheticInferenceBudget,
                        source: CrimsonLookupSource) throws -> CrimsonResult {
        try invokeBridge(query, budget: budget, source: source)
    }

    /// Runs one validated query and returns a bounded one-line simulated reply.
    static func performReply(_ query: CrimsonQuery,
                             budget: SyntheticInferenceBudget) -> String {
        do {
            let result = try perform(query, budget: budget)
            return formatReply(query: query, result: result)
        } catch {
            return providerUnavailableReply()
        }
    }

    static func providerUnavailableReply(mode: CrimsonReplyMode = .simulated) -> String {
        return mode == .snapshot
            ? "CRIMSON snapshot: provider unavailable"
            : "sim CRIMSON: provider unavailable"
    }

    static func simulatedCapabilityReply() -> String? {
        guard case .query(let query) = parseStructured("CRIMSON 2026-12-08 teacher=Grace title=Math Help") else {
            return nil
        }
        let budget = SyntheticInferenceBudget(callerDeadline: DispatchTime.now() + .seconds(2))
        return performReply(query, budget: budget)
    }

    // MARK: Bridge invocation

    private static func invokeBridge(_ query: CrimsonQuery,
                                     budget: SyntheticInferenceBudget,
                                     source: CrimsonLookupSource) throws -> CrimsonResult {
        let moduleDirectory: URL
        let node: URL
        do {
            moduleDirectory = try CrimsonRuntimeResources.moduleDirectory()
            node = try CrimsonRuntimeResources.vettedNode(nodeExecutable)
        } catch {
            throw CrimsonLookupError.providerUnavailable
        }
        // Execute only bytes that were hashed against the reviewed pins. The
        // private staged copy cannot be swapped by another account.
        let staged: URL
        do {
            staged = try CrimsonRuntimeResources.stageModules(from: moduleDirectory)
        } catch {
            throw CrimsonLookupError.providerUnavailable
        }
        defer { CrimsonRuntimeResources.removeStaged(staged) }
        let module = staged.appendingPathComponent("bridge.mjs")
        let payload: Data
        let arguments: [String]
        switch source {
        case .simulated:
            do {
                payload = try JSONEncoder().encode(CrimsonBridgeRequest(
                    date: query.date, teacher: query.teacher, title: query.title,
                    titleAny: query.titleAny, page: query.page))
            } catch {
                throw CrimsonLookupError.malformedRequest
            }
            arguments = [module.path]
        case .snapshot(let policy):
            var document: [String: Any]
            do {
                let loaded = try CrimsonSnapshotReader.documentWithMetadata(policy)
                document = loaded.document
                // A legacy undated non-dashboard state has no timestamp in the
                // file. Use the checked file modification time so it still
                // expires automatically; the writer account already owns the
                // file and its modification time.
                if let state = document["state"] as? String, state != "DASHBOARD",
                   document["observedAt"] == nil {
                    document["observedAt"] = CrimsonSnapshotClock.iso8601(loaded.modifiedAt)
                }
            } catch {
                throw CrimsonLookupError.providerUnavailable
            }
            var request: [String: Any] = [
                "date": query.date, "page": query.page,
                // The listener's own current clock, never a clock from the file.
                "clock": CrimsonSnapshotClock.iso8601(),
                "snapshot": document,
            ]
            if let teacher = query.teacher { request["teacher"] = teacher }
            if let title = query.title { request["title"] = title }
            if let titleAny = query.titleAny { request["titleAny"] = titleAny }
            guard JSONSerialization.isValidJSONObject(request) else {
                throw CrimsonLookupError.malformedRequest
            }
            do {
                payload = try JSONSerialization.data(withJSONObject: request)
            } catch {
                throw CrimsonLookupError.malformedRequest
            }
            arguments = [module.path, "--snapshot"]
        }
        let now = DispatchTime.now()
        let remaining = budget.callerDeadline.uptimeNanoseconds > now.uptimeNanoseconds
            ? budget.callerDeadline.uptimeNanoseconds - now.uptimeNanoseconds : 0
        let timeoutNanos = min(remaining, bridgeTimeoutNanos)
        guard timeoutNanos > 0 else { throw CrimsonLookupError.providerUnavailable }

        let process = Process()
        process.executableURL = node
        process.arguments = arguments
        process.currentDirectoryURL = staged
        process.environment = ["PATH": "/usr/bin:/bin"]
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice

        let outputDone = DispatchSemaphore(value: 0)
        let outputLock = NSLock()
        var captured = Data()
        var overflow = false
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = outputPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                outputLock.lock()
                if captured.count + chunk.count <= outputLimit {
                    captured.append(chunk)
                } else {
                    overflow = true
                    captured = Data()
                }
                outputLock.unlock()
            }
            outputDone.signal()
        }

        let exitSignal = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exitSignal.signal() }
        do {
            try process.run()
        } catch {
            throw CrimsonLookupError.providerUnavailable
        }

        do {
            try inputPipe.fileHandleForWriting.write(contentsOf: payload)
            try inputPipe.fileHandleForWriting.close()
        } catch {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw CrimsonLookupError.providerUnavailable
        }

        let waitMilliseconds = Int(timeoutNanos / 1_000_000)
        if exitSignal.wait(timeout: .now() + .milliseconds(max(1, waitMilliseconds))) == .timedOut {
            if process.isRunning { process.terminate() }
            if exitSignal.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
            } else {
                process.waitUntilExit()
            }
            throw CrimsonLookupError.providerUnavailable
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw CrimsonLookupError.providerUnavailable
        }
        guard outputDone.wait(timeout: .now() + .seconds(1)) == .success else {
            throw CrimsonLookupError.providerUnavailable
        }
        outputLock.lock()
        let data = captured
        let exceeded = overflow
        outputLock.unlock()
        guard !exceeded, !data.isEmpty, data.count <= outputLimit else {
            throw CrimsonLookupError.providerUnavailable
        }
        let envelope: CrimsonBridgeEnvelope
        do {
            envelope = try JSONDecoder().decode(CrimsonBridgeEnvelope.self, from: data)
        } catch {
            throw CrimsonLookupError.providerUnavailable
        }
        guard envelope.ok, envelope.error == nil, let result = envelope.result,
              validResult(result, for: query) else {
            throw CrimsonLookupError.providerUnavailable
        }
        return result
    }

    private static func safeText(_ value: String, maxLength: Int) -> Bool {
        let scalars = value.unicodeScalars
        guard !value.isEmpty, value.count <= maxLength,
              !value.contains("<|"), !value.contains("|>") else { return false }
        return !scalars.contains { scalar in
            scalar.value < 0x20 || (0x7f...0x9f).contains(scalar.value) ||
                scalar.value == 0x2028 || scalar.value == 0x2029
        }
    }

    private static func validSession(_ session: CrimsonSession) -> Bool {
        guard safeText(session.title, maxLength: 250),
              safeText(session.teacher, maxLength: 120),
              allowedAvailability.contains(session.availability) else { return false }
        if let room = session.room, !safeText(room, maxLength: 60) { return false }
        if let spots = session.spotsRemaining {
            guard (0...99_999).contains(spots) else { return false }
            if session.availability == "OPEN" && spots == 0 { return false }
            if session.availability != "OPEN" && spots > 0 { return false }
        } else if session.availability == "OPEN" {
            // OPEN with an unknown count is a valid distinct state.
            return true
        }
        return true
    }

    /// Validates dates, pagination and row shape against the request. A wrong
    /// source date or a page that does not match the request fails closed.
    private static func validResult(_ result: CrimsonResult,
                                    for query: CrimsonQuery) -> Bool {
        let observedOK = result.observedAt.map(isValidTimestamp) ?? false
        switch result.kind {
        case "RESULT":
            guard result.total >= 1, result.total <= 999,
                  result.totalPages == result.total,
                  result.page == query.page, result.page <= result.total,
                  result.displayedDate == query.date, observedOK,
                  result.sessions.count == 1,
                  validSession(result.sessions[0]) else { return false }
            return true
        case "PAGE_OUT_OF_RANGE":
            guard result.sessions.isEmpty, result.total >= 1, result.total <= 999,
                  result.totalPages == result.total,
                  result.page == query.page, result.page > result.total,
                  result.displayedDate == query.date, observedOK else { return false }
            return true
        case "NO_MATCH", "NO_SESSIONS":
            guard result.sessions.isEmpty, result.total == 0, result.totalPages == 0,
                  result.page == 1, result.displayedDate == query.date, observedOK else {
                return false
            }
            return true
        case "STALE":
            guard result.sessions.isEmpty, result.total == 0, result.totalPages == 0,
                  result.page == 1, observedOK,
                  result.displayedDate == query.date || result.displayedDate == nil else {
                return false
            }
            return true
        case "DATE_NOT_DISPLAYED":
            guard result.sessions.isEmpty, result.total == 0, result.totalPages == 0,
                  result.page == 1, let date = result.displayedDate,
                  isValidChicagoDate(date), date != query.date, observedOK else { return false }
            return true
        case "AUTHENTICATION_REQUIRED", "PROVIDER_UNAVAILABLE":
            return result.sessions.isEmpty && result.total == 0 &&
                result.totalPages == 0 && result.page == 1 &&
                result.displayedDate == nil && (result.observedAt == nil || observedOK)
        case "INVALID_DATA":
            return result.sessions.isEmpty && result.total == 0 &&
                result.totalPages == 0 && result.page == 1 &&
                result.displayedDate == nil && result.observedAt == nil
        default:
            return false
        }
    }

    // MARK: Formatting

    static func availabilityText(_ session: CrimsonSession) -> String {
        switch session.availability {
        case "OPEN":
            if let spots = session.spotsRemaining, spots > 0 { return "\(spots) open spots" }
            return "open, count unknown"
        case "FULL": return "full"
        case "UNAVAILABLE": return "unavailable"
        case "UNKNOWN": return "unknown"
        default: return "unknown"
        }
    }

    static func roomText(_ session: CrimsonSession) -> String {
        if let room = session.room { return "room \(room)" }
        return "room unknown"
    }

    /// Clips on a Character (grapheme) boundary so multi-byte Unicode text
    /// stays valid UTF-8 and never splits a scalar or emoji sequence.
    static func clipUTF8(_ text: String, maxBytes: Int) -> String {
        if text.utf8.count <= maxBytes { return text }
        let ellipsis = "…"
        let budget = maxBytes - ellipsis.utf8.count
        guard budget > 0 else { return "" }
        var output = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > budget { break }
            output.append(character)
            used += size
        }
        return output + ellipsis
    }

    /// Simulated replies keep the verified `sim CRIMSON` prefix. Snapshot
    /// replies say `CRIMSON snapshot` so a stored capture is never presented as
    /// a real-time fetch. Both stay inside the existing 96-byte reply bound.
    static func formatReply(query: CrimsonQuery, result: CrimsonResult,
                            mode: CrimsonReplyMode = .simulated) -> String {
        let label = mode == .snapshot ? "CRIMSON snapshot" : "sim CRIMSON"
        let message: String
        switch result.kind {
        case "RESULT":
            guard let session = result.sessions.first, let date = result.displayedDate else {
                return finalize("\(label): invalid or unrecognized data", mode: mode)
            }
            let prefix = "\(label) \(result.page)/\(result.total): "
            let room = roomText(session)
            let availability = availabilityText(session)
            let nextPage = result.page + 1
            let hint = result.page < result.total ? "(next page=\(nextPage))" : ""
            func natural(includeRoom: Bool, includeAvailability: Bool,
                         includeHint: Bool) -> String {
                var parts = ["\(session.title) with \(session.teacher)"]
                if includeRoom { parts.append(room) }
                if includeAvailability { parts.append(availability) }
                parts.append(date)
                var text = prefix + parts.joined(separator: ", ")
                if includeHint && !hint.isEmpty { text += " " + hint }
                return text
            }
            var candidates = [
                natural(includeRoom: true, includeAvailability: true, includeHint: true),
                natural(includeRoom: false, includeAvailability: true, includeHint: true),
                natural(includeRoom: false, includeAvailability: false, includeHint: true),
            ]
            let suffix = ", \(date)" + (hint.isEmpty ? "" : " " + hint)
            let labelBudget = SyntheticConversationContext.replyBytes - prefix.utf8.count -
                suffix.utf8.count
            if labelBudget > 4 {
                // Prefer clipping only the title so a partner fragment is
                // never left dangling after "with".
                let teacherSuffix = ", \(session.teacher)" + suffix
                let titleWithTeacherBudget = SyntheticConversationContext.replyBytes -
                    prefix.utf8.count - teacherSuffix.utf8.count
                if titleWithTeacherBudget > 4 {
                    candidates.append(prefix +
                        clipUTF8(session.title, maxBytes: titleWithTeacherBudget) +
                        teacherSuffix)
                }
                candidates.append(prefix + clipUTF8(session.title, maxBytes: labelBudget) + suffix)
            }
            let plainSuffix = ", \(date)"
            let titleBudget = SyntheticConversationContext.replyBytes - prefix.utf8.count -
                plainSuffix.utf8.count
            if titleBudget > 4 {
                candidates.append(prefix + clipUTF8(session.title, maxBytes: titleBudget) + plainSuffix)
            }
            if let fit = candidates.first(where: { SyntheticConversationContext.validReply($0) }) {
                return fit
            }
            message = "\(label) \(result.page)/\(result.total): details too long for reply"
        case "PAGE_OUT_OF_RANGE":
            message = "\(label) page \(result.page)/\(result.total) out of range"
        case "NO_MATCH":
            message = "\(label) \(result.displayedDate ?? query.date): no matching sessions"
        case "NO_SESSIONS":
            message = "\(label) \(result.displayedDate ?? query.date): no sessions listed (confirmed empty date)"
        case "DATE_NOT_DISPLAYED":
            message = "\(label) \(query.date): date not displayed (source \(result.displayedDate ?? "unknown"))"
        case "AUTHENTICATION_REQUIRED":
            message = "\(label): sign-in required; no lookup"
        case "STALE":
            if result.displayedDate == nil {
                message = "\(label): stale provider state (observed \(result.observedAt ?? "unknown"))"
            } else {
                message = "\(label) \(result.displayedDate ?? query.date): stale data (observed \(result.observedAt ?? "unknown"))"
            }
        case "INVALID_DATA":
            message = "\(label): invalid or unrecognized data"
        case "PROVIDER_UNAVAILABLE":
            message = providerUnavailableReply(mode: mode)
        default:
            message = "\(label): invalid or unrecognized data"
        }
        return finalize(message, mode: mode)
    }

    /// Rewrites a reply built by a helper to snapshot wording so no stored
    /// capture is described as a simulated or real-time answer.
    static func relabel(_ reply: String, mode: CrimsonReplyMode) -> String {
        guard mode == .snapshot else { return reply }
        if reply.hasPrefix("CRIMSON snapshot") { return reply }
        let source = "sim CRIMSON"
        if reply.hasPrefix(source) {
            return "CRIMSON snapshot" + reply.dropFirst(source.count)
        }
        return "CRIMSON snapshot: " + reply
    }

    static func finalize(_ message: String, mode: CrimsonReplyMode = .simulated) -> String {
        if SyntheticConversationContext.validReply(message) {
            return message
        }
        return mode == .snapshot
            ? "CRIMSON snapshot: reply unavailable"
            : "sim CRIMSON: reply unavailable"
    }
}

import Foundation

// Deterministic natural-language routing for the offline Crimson Hour path.
// No model, external API, network, Messages database or live portal is used.
// Relative dates use America/Chicago and an injectable clock. Replies stay
// within SyntheticConversationContext.validReply and never claim enrollment.

enum CrimsonIntent {
    case list, find, availability, enroll, lookup
}

enum CrimsonModelDateResolution {
    case none
    case found(String)
    case invalid
    case ambiguous
}

enum CrimsonModelFieldResult<T> {
    case empty
    case valid(T)
    case invalid
    case ambiguous
}

struct CrimsonQueryContext {
    var date: String
    var teacher: String?
    var title: String?
    var titleAny: [String]?
    var intent: CrimsonIntent
    var total: Int
    /// Absolute expiry for follow-up selection context. Nil keeps legacy
    /// fixture contexts usable; the router always sets this value.
    var expiresAt: Date? = nil
}

/// Bounded conversation state. It is valid only while the last committed
/// route exchange matches the reply that produced the state, so RESET,
/// context eviction and non-Crimson turns clear follow-up context safely.
final class CrimsonConversation {
    private let lock = NSLock()
    private var context: CrimsonQueryContext?
    private var pendingTurn: (user: String, reply: String)?

    func active(for history: [SyntheticConversationExchange],
                now: Date? = nil) -> CrimsonQueryContext? {
        lock.lock()
        defer { lock.unlock() }
        guard let context, let pending = pendingTurn, let last = history.last,
              last.user == pending.user, last.assistant == pending.reply else {
            self.context = nil
            pendingTurn = nil
            return nil
        }
        if let expiresAt = context.expiresAt, (now ?? Date()) >= expiresAt {
            self.context = nil
            pendingTurn = nil
            return nil
        }
        return context
    }

    func commit(prompt: String, reply: String, context: CrimsonQueryContext?, clear: Bool) {
        lock.lock()
        defer { lock.unlock() }
        self.context = clear ? nil : context
        pendingTurn = (prompt, reply)
    }
}

enum CrimsonNaturalLanguage {
    private enum DateParse {
        case none
        case found(String)
        case invalid
        case ambiguous
    }

    // MARK: Clock and dates

    /// Fixed synthetic clock for the offline console, matching the base fixture.
    static let fixtureClock: Date = {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: "2026-12-08T15:00:00Z") ?? Date(timeIntervalSince1970: 0)
    }()

    /// Follow-up selections expire after five minutes without a new selection.
    static let contextTTLSeconds: TimeInterval = 300

    private static let chicago: TimeZone = TimeZone(identifier: "America/Chicago")
        ?? TimeZone(secondsFromGMT: -6 * 3_600) ?? TimeZone.current

    private static func calendar() -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = chicago
        return value
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = chicago
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dayString(offsetDays: Int, from clock: Date) -> String {
        let cal = calendar()
        let start = cal.startOfDay(for: clock)
        let target = cal.date(byAdding: .day, value: offsetDays, to: start) ?? start
        return dateFormatter.string(from: target)
    }

    private static func todayString(_ clock: Date) -> String {
        dayString(offsetDays: 0, from: clock)
    }

    // MARK: Normalization and vocabulary

    static func normalize(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
        var output = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "-" {
                output.append(scalar)
            } else {
                output.append(" ")
            }
        }
        return String(output).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .map(String.init).joined(separator: " ")
    }

    private static func stripPossessive(_ token: String) -> String {
        if token.hasSuffix("'s") { return String(token.dropLast(2)) }
        if token.hasSuffix("'") { return String(token.dropLast()) }
        return token
    }

    private static let weekdayTokens: [String: Int] = [
        "sunday": 1, "sun": 1, "monday": 2, "mon": 2,
        "tuesday": 3, "tue": 3, "tues": 3, "wednesday": 4, "wed": 4, "weds": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5,
        "friday": 6, "fri": 6, "saturday": 7, "sat": 7,
    ]

    private static let monthTokens: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11,
        "dec": 12, "december": 12,
    ]

    static let knownTeacherNames: Set<String> = [
        "grace", "rider", "smith", "lee", "ford", "aurora",
    ]

    private static let fillerWords: Set<String> = [
        "who", "what", "whats", "when", "where", "which", "does", "do", "did",
        "is", "are", "am", "was", "were", "have", "has", "had", "any", "some",
        "spots", "spot", "left", "remaining", "remain", "open", "opened",
        "available", "availability", "space", "spaces", "crimson", "hour", "hours",
        "session", "sessions", "class", "classes", "show", "list", "find", "see",
        "me", "my", "i", "you", "can", "could", "would", "please", "tell",
        "about", "for", "of", "on", "at", "in", "to", "the", "a", "an", "and",
        "or", "with", "from", "by", "get", "give", "need", "want", "looking",
        "look", "there", "here", "yes", "no", "ok", "okay", "sign", "up",
        "enroll", "enrollment", "register", "book", "reserve", "join", "put",
        "today", "tonight", "tonite", "2day", "tomorrow", "tmrw", "tmr", "tom",
        "tommorow", "tomorow", "2morrow", "yesterday", "yday", "yesterdy", "next",
        "last", "week", "month", "soon", "sometime", "later", "weekend", "after",
        "day", "days", "week", "weeks", "monday", "mon", "tuesday", "tue", "tues", "wednesday", "wed",
        "weds", "thursday", "thu", "thur", "thurs", "friday", "fri", "saturday",
        "sat", "sunday", "sun", "january", "jan", "february", "feb", "march",
        "mar", "april", "apr", "may", "june", "jun", "july", "jul", "august",
        "aug", "september", "sep", "sept", "october", "oct", "november", "nov",
        "december", "dec", "how", "many", "much", "free", "busy", "mr", "mrs",
        "ms", "miss", "dr", "mx", "tutor", "teacher", "first", "second", "third",
        "fourth", "fifth", "1st", "2nd", "3rd", "4th", "5th", "two", "three",
        "four", "five", "actually", "just", "still", "now", "currently", "right",
        "then", "too", "also", "maybe", "perhaps", "this", "that", "these", "those",
        "it", "they", "them", "we", "us", "i", "you",
        "sixth", "6th", "six", "seventh", "7th", "seven", "eighth", "8th",
        "eight", "ninth", "9th", "nine",
    ]

    private static let titleContentWords: Set<String> = [
        "quiet", "study", "hall", "math", "help", "science", "lab", "retake",
        "robotics", "teacher",
    ]

    private static let teacherStopWords: Set<String> = fillerWords.union(titleContentWords)

    private static let requestCues: Set<String> = [
        "does", "do", "show", "find", "list", "who", "what", "is", "are",
        "has", "have", "sign", "enroll", "register", "book", "reserve",
        "spots", "spot", "left", "available", "open", "teacher", "with", "for",
    ]

    static func cleanedTokens(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map { stripPossessive(String($0)) }
    }

    private static func hasPhrase(_ tokens: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, phrase.count <= tokens.count else { return false }
        for start in 0...(tokens.count - phrase.count) {
            if Array(tokens[start..<(start + phrase.count)]) == phrase { return true }
        }
        return false
    }

    private static let spotPhrases: [[String]] = [
        ["spots", "left"], ["spot", "left"], ["open", "spots"],
        ["spots", "remaining"], ["spots", "available"], ["any", "spots"],
        ["spots", "open"], ["any", "open"], ["spots", "are", "left"],
        ["open", "spot"], ["spot", "remaining"], ["spot", "available"],
    ]

    private static func hasSpotPhrase(_ normalized: String) -> Bool {
        let tokens = cleanedTokens(normalized)
        return spotPhrases.contains { hasPhrase(tokens, $0) }
    }

    private static func hasStudyDomain(_ normalized: String) -> Bool {
        let tokens = cleanedTokens(normalized)
        return hasPhrase(tokens, ["study", "hall"]) ||
            hasPhrase(tokens, ["quiet", "study"]) ||
            hasPhrase(tokens, ["science", "lab"])
    }

    private static func isEnroll(_ normalized: String) -> Bool {
        let tokens = cleanedTokens(normalized)
        if tokens.contains(where: {
            $0.hasPrefix("enroll") || $0.hasPrefix("register") || $0 == "signup"
        }) { return true }
        let phrases: [[String]] = [
            ["sign", "me", "up"], ["sign", "up"], ["book", "me"],
            ["reserve", "me"], ["reserve", "a"], ["join", "crimson"],
            ["put", "me", "in"], ["put", "me", "down"], ["add", "me", "to"],
            ["count", "me", "in"],
        ]
        return phrases.contains { hasPhrase(tokens, $0) }
    }

    private static let enrollShapeWords: Set<String> = fillerWords
        .union(knownTeacherNames).union(titleContentWords)
        .union(["one", "two", "three", "four", "five", "example", "sign", "signup",
                "enroll", "enrollment", "register", "book", "reserve", "put", "add",
                "count", "join"])

    private static func isEnrollShape(_ tokens: [String]) -> Bool {
        for token in tokens {
            if isDateLikeToken(token) { continue }
            if enrollShapeWords.contains(token) { continue }
            if let value = Int(token), (1...9).contains(value) { continue }
            return false
        }
        return true
    }

    private static func isCancel(_ normalized: String) -> Bool {
        let tokens = cleanedTokens(normalized)
        if tokens.contains("cancel") || tokens.contains("nevermind") || tokens.contains("nvm") {
            return true
        }
        let phrases: [[String]] = [
            ["never", "mind"], ["forget", "it"], ["no", "thanks"],
            ["no", "thank", "you"], ["scratch", "that"],
        ]
        return phrases.contains { hasPhrase(tokens, $0) }
    }

    private static let availabilityFollowUpWords: Set<String> = [
        "how", "many", "much", "spots", "spot", "left", "are", "is", "open",
        "available", "remaining", "remain", "any", "there", "now", "still", "do",
        "we", "have", "it", "they", "them", "show", "me",
    ]

    private static func isAvailabilityFollowUp(_ normalized: String) -> Bool {
        let tokens = cleanedTokens(normalized)
        guard !tokens.isEmpty else { return false }
        let hasSpotWord = tokens.contains {
            ["spots", "spot", "left", "open", "available", "remaining"].contains($0)
        }
        guard hasSpotWord else { return false }
        return tokens.allSatisfy { availabilityFollowUpWords.contains($0) }
    }

    private static func parseOrdinal(_ normalized: String) -> Int? {
        let tokens = normalized.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return nil }
        let words = ["first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3,
                     "3rd": 3, "fourth": 4, "4th": 4, "fifth": 5, "5th": 5,
                     "sixth": 6, "6th": 6, "seventh": 7, "7th": 7,
                     "eighth": 8, "8th": 8, "ninth": 9, "9th": 9,
                     "two": 2, "three": 3, "four": 4, "five": 5,
                     "six": 6, "seven": 7, "eight": 8, "nine": 9]
        let skip: Set<String> = ["the", "option", "number", "result", "session",
                                 "one", "please", "choice", "pick", "item", "row",
                                 "entry", "maybe", "perhaps"]
        let rest = tokens.filter { !skip.contains($0) }
        guard rest.count == 1, let token = rest.first else { return nil }
        if let value = words[token] { return value }
        if let value = Int(token), (1...9).contains(value) { return value }
        return nil
    }

    private static func parseEnrollOrdinal(_ normalized: String) -> Int? {
        let tokens = cleanedTokens(normalized)
        let wrapper: Set<String> = [
            "sign", "me", "up", "for", "the", "one", "please", "enroll",
            "register", "book", "reserve", "put", "in", "a", "option", "number",
            "result", "session", "choice", "pick", "it", "that", "to", "join",
            "crimson", "hour",
        ]
        let words = ["first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3,
                     "3rd": 3, "fourth": 4, "4th": 4, "fifth": 5, "5th": 5,
                     "sixth": 6, "6th": 6, "seventh": 7, "7th": 7,
                     "eighth": 8, "8th": 8, "ninth": 9, "9th": 9,
                     "six": 6, "seven": 7, "eight": 8, "nine": 9]
        var found: Int?
        for token in tokens {
            if wrapper.contains(token) { continue }
            let value = words[token] ?? Int(token).flatMap { (1...9).contains($0) ? $0 : nil }
            guard let value, found == nil else { return nil }
            found = value
        }
        return found
    }

    private static func isDateLikeToken(_ token: String) -> Bool {
        return token.contains("-") && token.contains { $0.isNumber }
    }

    static func mayBeCrimson(_ prompt: String) -> Bool {
        let normalized = normalize(prompt)
        guard !normalized.isEmpty else { return false }
        let tokens = cleanedTokens(normalized)
        if tokens.contains("crimson") { return true }
        if hasSpotPhrase(normalized) || hasStudyDomain(normalized) { return true }
        if isAvailabilityFollowUp(normalized) { return true }
        if isEnroll(normalized) && isEnrollShape(tokens) { return true }
        if normalized.hasPrefix("what about ") || normalized.hasPrefix("how about ") {
            let dateWords: Set<String> = ["today", "tonight", "tonite", "2day", "tomorrow",
                "tmrw", "tmr", "tom", "tommorow", "tomorow", "2morrow", "yesterday",
                "yday", "yesterdy", "next", "week", "month", "weekend", "day", "after"]
            if tokens.contains(where: {
                isDateLikeToken($0) || dateWords.contains($0) ||
                    weekdayTokens[$0] != nil || monthTokens[$0] != nil ||
                    canonicalTeacherToken($0) != nil
            }) { return true }
            if hasStudyDomain(normalized) { return true }
        }
        if parseOrdinal(normalized) != nil { return true }
        if isCancel(normalized) { return true }
        let hasKnown = !knownTeachers(in: tokens).isEmpty
        if hasKnown && tokens.contains(where: { requestCues.contains($0) }) { return true }
        return false
    }

    // MARK: Date parsing

    private static func parseDateReference(_ normalized: String, tokens: [String],
                                           clock: Date) -> DateParse {
        var found = Set<String>()

        if let regex = try? NSRegularExpression(pattern: #"\b\d{4}-\d{2}-\d{2}\b"#) {
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            for match in regex.matches(in: normalized, range: range) {
                guard let tokenRange = Range(match.range, in: normalized) else { continue }
                let value = String(normalized[tokenRange])
                guard CrimsonLookup.isValidChicagoDate(value) else { return .invalid }
                found.insert(value)
            }
        }

        let cal = calendar()
        let currentYear = cal.component(.year, from: clock)
        let monthPattern = #"\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+(\d{1,2})(?:st|nd|rd|th)?\b"#
        if let regex = try? NSRegularExpression(pattern: monthPattern) {
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            for match in regex.matches(in: normalized, range: range) {
                guard let monthRange = Range(match.range(at: 1), in: normalized),
                      let dayRange = Range(match.range(at: 2), in: normalized),
                      let month = monthValue(String(normalized[monthRange])),
                      let day = Int(normalized[dayRange]) else { continue }
                var year = currentYear
                var candidate = String(format: "%04d-%02d-%02d", year, month, day)
                guard CrimsonLookup.isValidChicagoDate(candidate) else { return .invalid }
                if let parsed = dateFormatter.date(from: candidate) {
                    let diff = cal.dateComponents([.day], from: cal.startOfDay(for: clock),
                                                  to: cal.startOfDay(for: parsed)).day ?? 0
                    if diff < -183 {
                        year += 1
                        candidate = String(format: "%04d-%02d-%02d", year, month, day)
                        guard CrimsonLookup.isValidChicagoDate(candidate) else { return .invalid }
                    }
                }
                found.insert(candidate)
            }
        }

        let todayTokens: Set<String> = ["today", "tonight", "tonite", "2day"]
        let tomorrowTokens: Set<String> = ["tomorrow", "tmrw", "tmr", "tom",
                                          "tommorow", "tomorow", "2morrow"]
        let yesterdayTokens: Set<String> = ["yesterday", "yday", "yesterdy"]
        let todayWeekday = cal.component(.weekday, from: clock)
        let numberWords: [String: Int] = [
            "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
            "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        ]
        func offsetNumber(_ token: String) -> Int? {
            if let value = numberWords[token] { return value }
            return Int(token)
        }
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if todayTokens.contains(token) {
                found.insert(dayString(offsetDays: 0, from: clock))
            } else if tomorrowTokens.contains(token) {
                found.insert(dayString(offsetDays: 1, from: clock))
            } else if yesterdayTokens.contains(token) {
                found.insert(dayString(offsetDays: -1, from: clock))
            } else if token == "day", index + 2 < tokens.count,
                      tokens[index + 1] == "after", tomorrowTokens.contains(tokens[index + 2]) {
                found.insert(dayString(offsetDays: 2, from: clock))
                index += 2
            } else if token == "in", index + 2 < tokens.count,
                      let amount = offsetNumber(tokens[index + 1]),
                      ["day", "days", "week", "weeks"].contains(tokens[index + 2]) {
                let isWeek = tokens[index + 2].hasPrefix("week")
                let maxAmount = isWeek ? 8 : 30
                guard (1...maxAmount).contains(amount) else { return .invalid }
                found.insert(dayString(offsetDays: isWeek ? amount * 7 : amount, from: clock))
                index += 2
            } else if index + 3 < tokens.count,
                      let amount = offsetNumber(token),
                      ["day", "days", "week", "weeks"].contains(tokens[index + 1]),
                      tokens[index + 2] == "from",
                      ["now", "today"].contains(tokens[index + 3]) {
                let isWeek = tokens[index + 1].hasPrefix("week")
                let maxAmount = isWeek ? 8 : 30
                guard (1...maxAmount).contains(amount) else { return .invalid }
                found.insert(dayString(offsetDays: isWeek ? amount * 7 : amount, from: clock))
                index += 3
            } else if let target = weekdayTokens[token] {
                let previous = index > 0 ? tokens[index - 1] : ""
                let isNext = previous == "next"
                let isLast = previous == "last"
                var ahead = (target - todayWeekday + 7) % 7
                if isNext && ahead == 0 { ahead = 7 }
                if isLast { ahead = ahead == 0 ? -7 : ahead - 7 }
                found.insert(dayString(offsetDays: ahead, from: clock))
            }
            index += 1
        }

        if found.isEmpty {
            let ambiguous = ["next week", "next month", "this week", "sometime", "soon",
                             "later", "weekend", "someday", "some day", "in a while"]
            if ambiguous.contains(where: { normalized.contains($0) }) { return .ambiguous }
            return .none
        }
        if found.count > 1 { return .ambiguous }
        guard let value = found.first else { return .none }
        return .found(value)
    }

    private static func monthValue(_ token: String) -> Int? {
        return monthTokens[token]
    }

    // MARK: Model interpretation validation

    // Validates a date token proposed by the experimental local interpeter.
    // Resolution stays deterministic and uses the same Chicago calendar.
    static func resolveModelDateToken(_ raw: String,
                                      clock: Date) -> CrimsonModelDateResolution {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return .none }
        guard normalized.utf8.count <= 32 else { return .invalid }
        let tokens = cleanedTokens(normalized)
        switch parseDateReference(normalized, tokens: tokens, clock: clock) {
        case .found(let value): return .found(value)
        case .ambiguous: return .ambiguous
        case .invalid: return .invalid
        case .none: return .invalid
        }
    }

    // True when the prompt names a date or date phrase. Used by the
    // experimental hybrid to reject model-invented dates.
    static func hasDateEvidence(_ prompt: String, clock: Date) -> Bool {
        let normalized = normalize(prompt)
        let tokens = cleanedTokens(normalized)
        switch parseDateReference(normalized, tokens: tokens, clock: clock) {
        case .none: return false
        case .found, .ambiguous, .invalid: return true
        }
    }

    // Accepts only a known fictional teacher name, with optional honorific.
    static func classifyModelTeacher(_ raw: String) -> CrimsonModelFieldResult<String> {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return .empty }
        let tokens = cleanedTokens(normalized)
        let names = knownTeachers(in: tokens)
        if names.count > 1 { return .ambiguous }
        guard names.count == 1 else { return .invalid }
        let extras: Set<String> = [
            "mr", "mrs", "ms", "miss", "dr", "mx", "teacher", "tutor", "example",
        ]
        for token in tokens where !knownTeacherNames.contains(token) && !extras.contains(token) {
            return .invalid
        }
        return .valid(names[0])
    }

    static func classifyModelTitle(_ raw: String) -> CrimsonModelFieldResult<String> {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return .empty }
        guard normalized.utf8.count <= 60 else { return .invalid }
        let forbidden: Set<String> = [
            "crimson", "hour", "session", "sessions", "class", "classes", "spot", "spots",
            "open", "free", "available", "availability", "sign", "enroll", "enrollment",
            "register", "book", "reserve", "schedule", "meeting", "meetings", "taught",
            "today", "tonight", "tonite", "tomorrow", "tmrw", "tmr", "tom", "yesterday",
            "next", "last", "week", "weekend", "month", "first", "second", "third",
            "fourth", "fifth", "please", "never", "mind", "cancel", "cancelled",
        ]
        let tokens = normalized.split(separator: " ").map(String.init)
            .filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return .invalid }
        for token in tokens {
            if forbidden.contains(token) || weekdayTokens[token] != nil ||
                monthTokens[token] != nil { return .invalid }
        }
        let phrase = tokens.joined(separator: " ")
        guard phrase.utf8.count <= 60 else { return .invalid }
        return .valid(phrase)
    }

    // MARK: Filter extraction

    private static func isValidTeacherToken(_ token: String, allowTitleWords: Bool = false) -> Bool {
        guard token.count >= 2, !token.allSatisfy({ $0.isNumber }) else { return false }
        if fillerWords.contains(token) { return false }
        if !allowTitleWords && teacherStopWords.contains(token) { return false }
        if isDateLikeToken(token) { return false }
        return true
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let left = Array(a), right = Array(b)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        for (i, lc) in left.enumerated() {
            var current = [i + 1]
            for (j, rc) in right.enumerated() {
                current.append(min(previous[j + 1] + 1,
                                   current[j] + 1,
                                   previous[j] + (lc == rc ? 0 : 1)))
            }
            previous = current
        }
        return previous[right.count]
    }

    /// Maps a single known teacher token, including a small bounded typo,
    /// to its canonical synthetic name. Ambiguous typos return nil.
    private static func canonicalTeacherToken(_ token: String) -> String? {
        if knownTeacherNames.contains(token) { return token }
        guard token.count >= 3, !teacherStopWords.contains(token) else { return nil }
        let maxDistance = token.count >= 5 ? 2 : 1
        var best = maxDistance + 1
        var matches: [String] = []
        for name in knownTeacherNames.sorted() {
            let distance = editDistance(token, name)
            guard distance <= maxDistance else { continue }
            if distance < best {
                best = distance
                matches = [name]
            } else if distance == best && !matches.contains(name) {
                matches.append(name)
            }
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func knownTeachers(in tokens: [String]) -> [String] {
        var result: [String] = []
        for token in tokens {
            guard let name = canonicalTeacherToken(token) else { continue }
            if !result.contains(name) { result.append(name) }
        }
        return result
    }

    private static func extractTeacher(rawTokens: [String], tokens: [String]) -> String? {
        for raw in rawTokens where raw.hasSuffix("'s") {
            let base = String(raw.dropLast(2))
            if let known = canonicalTeacherToken(base) { return known }
            if isValidTeacherToken(base) { return base }
        }
        let lead: Set<String> = ["does", "do", "is", "are", "has", "have", "did",
                                 "for", "with", "by", "from", "teacher", "tutor",
                                 "mr", "ms", "mrs", "miss", "dr", "mx"]
        for (index, token) in tokens.enumerated() where lead.contains(token) {
            var next = index + 1
            if token == "teacher" && next < tokens.count && tokens[next] == "is" { next += 1 }
            guard next < tokens.count else { continue }
            let first = tokens[next]
            let resolved = canonicalTeacherToken(first)
            guard resolved != nil || isValidTeacherToken(first) else { continue }
            var parts = [resolved ?? first]
            let after = next + 1
            if after < tokens.count {
                let second = tokens[after]
                if isValidTeacherToken(second) && parts.count < 2 &&
                    canonicalTeacherToken(second) == nil {
                    // Keep a two-word fictional name such as "Grace Example".
                    parts.append(second)
                }
            }
            return parts.joined(separator: " ")
        }
        for token in tokens {
            if let known = canonicalTeacherToken(token) { return known }
        }
        return nil
    }

    private static func extractTitle(rawTokens: [String], tokens: [String],
                                     teacher: String?) -> (String?, [String]?) {
        let teacherTokens = Set((teacher ?? "").split(separator: " ")
            .map { stripPossessive(String($0)) })
        var content: [String] = []
        for raw in rawTokens {
            let token = stripPossessive(raw)
            guard token.count >= 2 else { continue }
            if fillerWords.contains(token) || teacherTokens.contains(token) { continue }
            if canonicalTeacherToken(token) != nil { continue }
            if isDateLikeToken(token) { continue }
            if token.allSatisfy({ $0.isNumber }) { continue }
            if !content.contains(token) { content.append(token) }
        }
        guard !content.isEmpty else { return (nil, nil) }
        let phrase = content.joined(separator: " ")
        return (phrase, content.count > 2 ? content : nil)
    }

    private static func detectIntent(_ normalized: String, tokens: [String],
                                     enroll: Bool) -> CrimsonIntent {
        if enroll { return .enroll }
        if hasSpotPhrase(normalized) || tokens.contains("spots") ||
            tokens.contains("available") || tokens.contains("free") {
            return .availability
        }
        if tokens.contains("find") || tokens.contains("search") ||
            normalized.contains("looking for") {
            return .find
        }
        if tokens.contains("show") || tokens.contains("list") ||
            normalized.contains("who has") || tokens.contains("sessions") {
            return .list
        }
        return .lookup
    }

    // MARK: Replies

    private static func firstValid(_ candidates: [String], fallback: String) -> String {
        for candidate in candidates where SyntheticConversationContext.validReply(candidate) {
            return candidate
        }
        return CrimsonLookup.finalize(fallback)
    }

    static func choiceReply(total: Int, enroll: Bool) -> String {
        if enroll {
            return firstValid([
                "sim CRIMSON: \(total) matches; reply an ordinal to preview; not enrolled",
                "sim CRIMSON: \(total) matches; say first or second; not enrolled",
            ], fallback: "sim CRIMSON: multiple matches; not enrolled")
        }
        return firstValid([
            "sim CRIMSON: \(total) matches; reply with an ordinal or never mind",
            "sim CRIMSON: \(total) matches; say first or second",
        ], fallback: "sim CRIMSON: multiple matches")
    }

    static func outOfRangeReply(total: Int) -> String {
        if total == 0 {
            return firstValid([
                "sim CRIMSON: no matches to choose from; never mind to stop",
            ], fallback: "sim CRIMSON: no matches")
        }
        let noun = total == 1 ? "match" : "matches"
        return firstValid([
            "sim CRIMSON: only \(total) \(noun); choose 1-\(max(1, total)) or never mind",
            "sim CRIMSON: only \(total) \(noun); reply with a valid choice",
        ], fallback: "sim CRIMSON: out of range")
    }

    static func dateAmbiguousReply() -> String {
        return firstValid([
            "sim CRIMSON: which date? Use today, tomorrow, a weekday, or YYYY-MM-DD",
            "sim CRIMSON: which date? Use a weekday or YYYY-MM-DD",
        ], fallback: "sim CRIMSON: date unclear")
    }

    static func teacherAmbiguousReply() -> String {
        return firstValid([
            "sim CRIMSON: which teacher? Say one teacher or never mind",
            "sim CRIMSON: multiple teachers; say one teacher",
        ], fallback: "sim CRIMSON: which teacher?")
    }

    static func dateInvalidReply() -> String {
        return firstValid([
            "sim CRIMSON: invalid date; use YYYY-MM-DD",
        ], fallback: "sim CRIMSON: invalid date")
    }

    static func cancelReply() -> String {
        return firstValid([
            "sim CRIMSON: cancelled. Nothing was changed.",
        ], fallback: "sim CRIMSON: cancelled.")
    }

    private static func compactAvailability(_ session: CrimsonSession) -> String {
        switch session.availability {
        case "OPEN":
            if let spots = session.spotsRemaining, spots > 0 { return "\(spots) open" }
            return "open, count unknown"
        case "FULL": return "full"
        case "UNAVAILABLE": return "unavailable"
        case "UNKNOWN": return "unknown"
        default: return "unknown"
        }
    }

    private static func previewReply(query: CrimsonQuery, result: CrimsonResult,
                                     mode: CrimsonReplyMode = .simulated) -> String {
        let label = mode == .snapshot ? "CRIMSON snapshot" : "sim CRIMSON"
        guard result.kind == "RESULT", let session = result.sessions.first,
              let date = result.displayedDate else {
            return CrimsonLookup.finalize("\(label): preview unavailable; not enrolled", mode: mode)
        }
        let prefix = "\(label) preview (not enrolled): "
        let detail = "\(date), \(session.title) with \(session.teacher), " +
            "\(CrimsonLookup.roomText(session)), \(compactAvailability(session))"
        var candidates = [prefix + detail]
        let suffix = ", \(date)"
        let name = "\(session.title) with \(session.teacher)"
        let budget = SyntheticConversationContext.replyBytes - prefix.utf8.count - suffix.utf8.count
        if budget > 4 {
            candidates.append(prefix + CrimsonLookup.clipUTF8(name, maxBytes: budget) + suffix)
        }
        if budget > 4 {
            candidates.append(prefix + CrimsonLookup.clipUTF8(session.title, maxBytes: budget) + suffix)
        }
        candidates.append("\(label) not enrolled: preview only: " + date)
        return firstValid(candidates, fallback: "\(label): preview only (not enrolled)")
    }

    private static func enrollmentFailureReply(query: CrimsonQuery,
                                               result: CrimsonResult,
                                               mode: CrimsonReplyMode = .simulated) -> String {
        let label = mode == .snapshot ? "CRIMSON snapshot" : "sim CRIMSON"
        switch result.kind {
        case "NO_MATCH":
            return CrimsonLookup.finalize("\(label): no matching session to preview; not enrolled", mode: mode)
        case "NO_SESSIONS":
            return CrimsonLookup.finalize("\(label) \(query.date): confirmed empty; not enrolled", mode: mode)
        case "DATE_NOT_DISPLAYED":
            return CrimsonLookup.finalize("\(label) \(query.date): date not displayed; not enrolled", mode: mode)
        case "STALE":
            return CrimsonLookup.finalize("\(label): stale data; no preview; not enrolled", mode: mode)
        case "AUTHENTICATION_REQUIRED":
            return CrimsonLookup.finalize("\(label): sign-in required; not enrolled", mode: mode)
        case "PROVIDER_UNAVAILABLE":
            return CrimsonLookup.providerUnavailableReply(mode: mode)
        default:
            return CrimsonLookup.finalize("\(label): invalid data; no preview; not enrolled", mode: mode)
        }
    }

    // MARK: Lookup execution

    private static func fetch(date: String, teacher: String?, title: String?,
                              titleAny: [String]?, page: Int,
                              budget: SyntheticInferenceBudget,
                              perform: CrimsonResponder.Perform) throws
        -> (CrimsonQuery, CrimsonResult) {
        let phraseQuery = CrimsonQuery(date: date, teacher: teacher, title: title, page: page)
        let phraseResult = try perform(phraseQuery, budget)
        if title != nil, let terms = titleAny, !terms.isEmpty,
           phraseResult.kind == "NO_MATCH" {
            let termsQuery = CrimsonQuery(date: date, teacher: teacher, title: nil,
                                          page: page, titleAny: terms)
            let termsResult = try perform(termsQuery, budget)
            return (termsQuery, termsResult)
        }
        return (phraseQuery, phraseResult)
    }

    static func runTurn(context: CrimsonQueryContext, page: Int,
                                clarifyOnMultiple: Bool,
                                budget: SyntheticInferenceBudget,
                                perform: CrimsonResponder.Perform,
                                replyMode: CrimsonReplyMode = .simulated) throws
        -> (String, CrimsonQueryContext) {
        let (query, result) = try fetch(date: context.date, teacher: context.teacher,
            title: context.title, titleAny: context.titleAny, page: page,
            budget: budget, perform: perform)
        var updated = context
        updated.total = result.total
        let reply: String
        switch result.kind {
        case "RESULT":
            if context.intent == .enroll {
                if result.total > 1 && clarifyOnMultiple {
                    reply = choiceReply(total: result.total, enroll: true)
                } else {
                    reply = previewReply(query: query, result: result, mode: replyMode)
                }
            } else if result.total > 1 && clarifyOnMultiple {
                reply = choiceReply(total: result.total, enroll: false)
            } else {
                reply = CrimsonLookup.formatReply(query: query, result: result, mode: replyMode)
            }
        case "PAGE_OUT_OF_RANGE":
            if context.intent == .enroll {
                reply = enrollmentFailureReply(query: query, result: result, mode: replyMode)
            } else {
                reply = outOfRangeReply(total: result.total)
            }
        default:
            if context.intent == .enroll {
                reply = enrollmentFailureReply(query: query, result: result, mode: replyMode)
            } else {
                reply = CrimsonLookup.formatReply(query: query, result: result, mode: replyMode)
            }
        }
        return (CrimsonLookup.finalize(reply, mode: replyMode), updated)
    }

    // MARK: Routing

    private static func finish(observe: ((CrimsonQueryContext?, String) -> Void)?,
                               replyMode: CrimsonReplyMode = .simulated,
                               prompt: String, reply: String,
                               context: CrimsonQueryContext?, clear: Bool,
                               conversation: CrimsonConversation) -> CrimsonRouteDecision {
        let bounded = CrimsonLookup.finalize(
            CrimsonLookup.relabel(reply, mode: replyMode), mode: replyMode)
        observe?(context, bounded)
        conversation.commit(prompt: prompt, reply: bounded, context: context, clear: clear)
        return .reply(bounded)
    }

    static func respond(_ prompt: String,
                        history: [SyntheticConversationExchange],
                        budget: SyntheticInferenceBudget,
                        clock: @escaping () -> Date,
                        perform: @escaping CrimsonResponder.Perform,
                        conversation: CrimsonConversation,
                        replyMode: CrimsonReplyMode = .simulated,
                        observe: ((CrimsonQueryContext?, String) -> Void)? = nil) -> CrimsonRouteDecision {
        let normalized = normalize(prompt)
        guard !normalized.isEmpty else { return .notCrimson }
        let rawTokens = normalized.split(separator: " ").map(String.init)
        let tokens = rawTokens.map(stripPossessive)
        let now = clock()
        let active = conversation.active(for: history, now: now)

        if active != nil && isCancel(normalized) {
            return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: cancelReply(), context: nil,
                          clear: true, conversation: conversation)
        }

        if let context = active, let ordinal = parseOrdinal(normalized) {
            if ordinal >= 1 && ordinal <= context.total {
                do {
                    let (reply, updated) = try runTurn(context: context, page: ordinal,
                        clarifyOnMultiple: false, budget: budget, perform: perform, replyMode: replyMode)
                    return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: reply, context: updated,
                                  clear: false, conversation: conversation)
                } catch {
                    return finish(observe: observe, replyMode: replyMode, prompt: prompt,
                                  reply: CrimsonLookup.providerUnavailableReply(),
                                  context: context, clear: false, conversation: conversation)
                }
            }
            return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: outOfRangeReply(total: context.total),
                          context: context, clear: false, conversation: conversation)
        }

        if let context = active, isEnroll(normalized),
           let ordinal = parseEnrollOrdinal(normalized) {
            guard ordinal >= 1 && ordinal <= context.total else {
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: outOfRangeReply(total: context.total),
                              context: context, clear: false, conversation: conversation)
            }
            var updated = context
            updated.intent = .enroll
            do {
                let (reply, next) = try runTurn(context: updated, page: ordinal,
                    clarifyOnMultiple: false, budget: budget, perform: perform, replyMode: replyMode)
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: reply, context: next,
                              clear: false, conversation: conversation)
            } catch {
                return finish(observe: observe, replyMode: replyMode, prompt: prompt,
                              reply: CrimsonLookup.providerUnavailableReply(),
                              context: context, clear: false, conversation: conversation)
            }
        }

        if let context = active,
           (normalized.hasPrefix("what about ") || normalized.hasPrefix("how about ")) {
            let prefixLength = normalized.hasPrefix("what about ") ? 11 : 10
            let remainder = String(normalized.dropFirst(prefixLength))
            let remainderRaw = remainder.split(separator: " ").map(String.init)
            let remainderTokens = remainderRaw.map(stripPossessive)
            if knownTeachers(in: remainderTokens).count > 1 {
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: teacherAmbiguousReply(),
                              context: context, clear: false, conversation: conversation)
            }
            let dateParse = parseDateReference(remainder, tokens: remainderTokens, clock: now)
            let newDate: String?
            switch dateParse {
            case .invalid:
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: dateInvalidReply(),
                              context: context, clear: false, conversation: conversation)
            case .ambiguous:
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: dateAmbiguousReply(),
                              context: context, clear: false, conversation: conversation)
            case .found(let value): newDate = value
            case .none: newDate = nil
            }
            let newTeacher = extractTeacher(rawTokens: remainderRaw, tokens: remainderTokens)
            guard newDate != nil || newTeacher != nil else {
                return finish(observe: observe, replyMode: replyMode, prompt: prompt,
                              reply: "sim CRIMSON: which date or teacher?",
                              context: context, clear: false, conversation: conversation)
            }
            var updated = context
            if let newDate { updated.date = newDate }
            if let newTeacher { updated.teacher = newTeacher }
            do {
                let (reply, next) = try runTurn(context: updated, page: 1,
                    clarifyOnMultiple: false, budget: budget, perform: perform, replyMode: replyMode)
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: reply, context: next,
                              clear: false, conversation: conversation)
            } catch {
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: CrimsonLookup.providerUnavailableReply(),
                              context: context, clear: false, conversation: conversation)
            }
        }

        if let context = active {
            let dateParse = parseDateReference(normalized, tokens: tokens, clock: now)
            var hasExplicitDate = true
            if case .none = dateParse { hasExplicitDate = false }
            let followTeachers = knownTeachers(in: tokens)
            if followTeachers.count > 1 {
                return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: teacherAmbiguousReply(),
                              context: context, clear: false, conversation: conversation)
            }
            let followTeacher = extractTeacher(rawTokens: rawTokens, tokens: tokens)
            let (followTitle, _) = extractTitle(rawTokens: rawTokens, tokens: tokens,
                                                teacher: followTeacher)
            let enroll = isEnroll(normalized)
            if !hasExplicitDate && followTeacher == nil && followTitle == nil &&
               (enroll || isAvailabilityFollowUp(normalized)) {
                var updated = context
                updated.intent = enroll ? .enroll : .availability
                do {
                    let (reply, next) = try runTurn(context: updated, page: 1,
                        clarifyOnMultiple: enroll || context.total > 1,
                        budget: budget, perform: perform, replyMode: replyMode)
                    return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: reply, context: next,
                                  clear: false, conversation: conversation)
                } catch {
                    return finish(observe: observe, replyMode: replyMode, prompt: prompt,
                                  reply: CrimsonLookup.providerUnavailableReply(),
                                  context: context, clear: false, conversation: conversation)
                }
            }
        }

        let hasCrimson = tokens.contains("crimson")
        let hasSpots = hasSpotPhrase(normalized)
        let hasStudy = hasStudyDomain(normalized)
        let enroll = isEnroll(normalized)
        let hasKnown = !knownTeachers(in: tokens).isEmpty
        let hasCue = tokens.contains { requestCues.contains($0) }
        guard hasCrimson || hasSpots || hasStudy ||
              (hasKnown && hasCue) || (enroll && (hasKnown || active != nil)) else {
            return .notCrimson
        }

        let dateParse = parseDateReference(normalized, tokens: tokens, clock: now)
        let date: String
        switch dateParse {
        case .found(let value):
            date = value
        case .invalid:
            return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: dateInvalidReply(),
                          context: active, clear: false, conversation: conversation)
        case .ambiguous:
            return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: dateAmbiguousReply(),
                          context: active, clear: active == nil, conversation: conversation)
        case .none:
            date = todayString(now)
        }

        if knownTeachers(in: tokens).count > 1 {
            return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: teacherAmbiguousReply(),
                          context: active, clear: active == nil, conversation: conversation)
        }
        let teacher = extractTeacher(rawTokens: rawTokens, tokens: tokens)
        let (title, titleAny) = extractTitle(rawTokens: rawTokens, tokens: tokens,
                                             teacher: teacher)
        let intent = detectIntent(normalized, tokens: tokens, enroll: enroll)
        let context = CrimsonQueryContext(date: date, teacher: teacher, title: title,
            titleAny: titleAny, intent: intent, total: 0,
            expiresAt: now.addingTimeInterval(contextTTLSeconds))
        let clarify = intent == .enroll || intent == .find || intent == .availability
        do {
            let (reply, updated) = try runTurn(context: context, page: 1,
                clarifyOnMultiple: clarify, budget: budget, perform: perform, replyMode: replyMode)
            return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: reply, context: updated,
                          clear: false, conversation: conversation)
        } catch {
            return finish(observe: observe, replyMode: replyMode, prompt: prompt, reply: CrimsonLookup.providerUnavailableReply(),
                          context: active, clear: false, conversation: conversation)
        }
    }
}

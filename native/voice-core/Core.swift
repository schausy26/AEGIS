import Foundation

// Pure, offline voice-core types: wake phrase, intent recognition, confidence,
// and in-memory conversation records. No network, model, or external service.

public enum Intent: String, Equatable, Sendable {
    case wake, stop, sleep, greeting, help, time, date, status, history, question, unknown
}

public struct RecognizedIntent: Equatable, Sendable {
    public let intent: Intent
    public let confidence: Double

    public init(intent: Intent, confidence: Double) {
        self.intent = intent
        self.confidence = confidence
    }
}

public enum WakePhrase {
    public static let phrase = "hey aegis"

    private struct Word {
        let token: String
        let range: Range<String.Index>
    }

    // Returns the text after "Hey AEGIS", or nil when the phrase is absent.
    // An empty string means only the wake phrase was spoken.
    public static func strip(_ text: String) -> String? {
        let words = wordsWithRanges(text)
        var index = 0
        while index + 1 < words.count {
            if words[index].token == "hey" && isAegis(words[index + 1].token) {
                let end = words[index + 1].range.upperBound
                let rest = String(text[end...])
                let trimmed = rest.drop { $0.isWhitespace || ",.!?;:-".contains($0) }
                return String(trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            index += 1
        }
        return nil
    }

    public static func contains(_ text: String) -> Bool {
        strip(text) != nil
    }

    private static func wordsWithRanges(_ text: String) -> [Word] {
        var words: [Word] = []
        var start: String.Index?
        var end: String.Index?
        for index in text.indices {
            let character = text[index]
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
                end = text.index(after: index)
            } else if let s = start, let e = end {
                words.append(Word(token: String(text[s..<e]).lowercased(), range: s..<e))
                start = nil
                end = nil
            }
        }
        if let s = start, let e = end {
            words.append(Word(token: String(text[s..<e]).lowercased(), range: s..<e))
        }
        return words
    }

    private static func isAegis(_ token: String) -> Bool {
        if token == "aegis" { return true }
        return token.count >= 4 && editDistanceAtMostOne(token, "aegis")
    }

    private static func editDistanceAtMostOne(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > 1 { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count && j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count > y.count { i += 1 }
            else if y.count > x.count { j += 1 }
            else { i += 1; j += 1 }
        }
        if i < x.count || j < y.count { edits += 1 }
        return edits <= 1
    }
}

public struct IntentRecognizer {
    public let threshold: Double

    private struct Rule {
        let intent: Intent
        let base: Double
        let phrases: [[String]]
    }

    private let rules: [Rule]

    public init(threshold: Double = 0.7) {
        self.threshold = threshold
        let make = IntentRecognizer.tokens
        rules = [
            Rule(intent: .stop, base: 0.98, phrases: [
                "stop", "stop talking", "stop listening", "cancel", "cancel that",
                "never mind", "nevermind", "quiet", "be quiet", "shut up", "enough", "halt"
            ].map(make)),
            Rule(intent: .sleep, base: 0.95, phrases: [
                "go to sleep", "sleep", "go idle", "goodbye", "good bye", "good night",
                "goodnight", "that's all", "thats all", "dismiss"
            ].map(make)),
            Rule(intent: .time, base: 0.93, phrases: [
                "what time is it", "what is the time", "what's the time", "whats the time",
                "tell me the time", "current time", "the time"
            ].map(make)),
            Rule(intent: .date, base: 0.92, phrases: [
                "what is the date", "what's the date", "whats the date", "what date is it",
                "what day is it", "what date", "what day", "what is today", "what's today",
                "today's date", "todays date", "the date"
            ].map(make)),
            Rule(intent: .history, base: 0.88, phrases: [
                "conversation history", "history", "what did i say", "what did we talk about",
                "what have we talked about", "read back"
            ].map(make)),
            Rule(intent: .help, base: 0.92, phrases: [
                "help", "what can you do", "commands", "what are your commands", "how do i use you"
            ].map(make)),
            Rule(intent: .status, base: 0.90, phrases: [
                "status", "what is your status", "what's your status", "are you listening",
                "are you awake", "are you there", "are you online", "health", "diagnostics"
            ].map(make)),
            Rule(intent: .greeting, base: 0.86, phrases: [
                "hello", "hi", "good morning", "good afternoon", "good evening", "hey"
            ].map(make)),
            Rule(intent: .wake, base: 1.0, phrases: ["hey aegis"].map(make))
        ]
    }

    public static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    public static func normalize(_ text: String) -> String {
        tokens(text).joined(separator: " ")
    }

    public func recognize(_ text: String, lastIntent: Intent? = nil) -> RecognizedIntent {
        let tokens = IntentRecognizer.tokens(text)
        let normalized = tokens.joined(separator: " ")
        guard !normalized.isEmpty else { return RecognizedIntent(intent: .unknown, confidence: 0.0) }

        var best: RecognizedIntent?
        for rule in rules {
            for phrase in rule.phrases where IntentRecognizer.contains(tokens, phrase) {
                let exact = normalized == phrase.joined(separator: " ")
                let score = min(0.99, rule.base + (exact ? 0.02 : 0))
                if best == nil || score > best!.confidence {
                    best = RecognizedIntent(intent: rule.intent, confidence: score)
                }
            }
        }
        if let found = best { return found }

        // Continuous conversational context: resolve short follow-ups from the last intent.
        let contextual: Set<Intent> = [.time, .date, .status, .history, .help, .greeting]
        if let last = lastIntent, contextual.contains(last) {
            let tomorrow = [["what", "about", "tomorrow"], ["and", "tomorrow"], ["how", "about", "tomorrow"]]
            if [.time, .date].contains(last), tomorrow.contains(where: { IntentRecognizer.contains(tokens, $0) }) {
                return RecognizedIntent(intent: .date, confidence: 0.86)
            }
            let repeatCues: [[String]] = [["again"], ["repeat", "that"], ["one", "more", "time"], ["say", "that", "again"]]
            if repeatCues.contains(where: { IntentRecognizer.contains(tokens, $0) }) {
                return RecognizedIntent(intent: last, confidence: 0.90)
            }
            if tokens.contains(where: { ["it", "that", "more"].contains($0) }) {
                return RecognizedIntent(intent: last, confidence: 0.72)
            }
        }
        if lastIntent != nil, tokens.contains("again") || tokens.contains("repeat") {
            return RecognizedIntent(intent: .unknown, confidence: 0.3)
        }

        let starters: Set<String> = [
            "what", "who", "when", "where", "why", "how", "which", "do", "does", "did",
            "can", "could", "is", "are", "will", "would", "should", "have", "has"
        ]
        if text.contains("?") || starters.contains(tokens[0]) {
            return RecognizedIntent(intent: .question, confidence: 0.6)
        }
        return RecognizedIntent(intent: .unknown, confidence: 0.2)
    }

    static func contains(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        for start in 0...(haystack.count - needle.count) {
            if Array(haystack[start..<(start + needle.count)]) == needle { return true }
        }
        return false
    }
}

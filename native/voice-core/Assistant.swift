import Foundation

public struct AssistantConfig: Sendable {
    public var idleTimeout: TimeInterval
    public var speechRate: Float
    public var confidenceThreshold: Double
    public var partialConfidenceThreshold: Double
    public var maxHistoryTurns: Int
    public var maxSpeechCharacters: Int

    public init(idleTimeout: TimeInterval = 45,
                speechRate: Float = 185,
                confidenceThreshold: Double = 0.7,
                partialConfidenceThreshold: Double = 0.8,
                maxHistoryTurns: Int = 100,
                maxSpeechCharacters: Int = 600) {
        self.idleTimeout = idleTimeout
        self.speechRate = speechRate
        self.confidenceThreshold = confidenceThreshold
        self.partialConfidenceThreshold = partialConfidenceThreshold
        self.maxHistoryTurns = maxHistoryTurns
        self.maxSpeechCharacters = maxSpeechCharacters
    }
}

public enum AssistantMode: String, Sendable {
    case idle, listening, speaking
}

// Synchronous coordinator. Callers must use one thread (normally the main
// thread). Recognizer partial and final text is supplied by an external audio
// adapter; this type does not open a microphone.
public final class VoiceAssistant {
    public enum Role: String, Sendable {
        case user, assistant, system
    }

    public struct Turn: Equatable, Sendable {
        public let role: Role
        public let text: String
        public let intent: Intent?
        public let confidence: Double?
        public let at: Date

        public init(role: Role, text: String, intent: Intent? = nil,
                    confidence: Double? = nil, at: Date) {
            self.role = role
            self.text = text
            self.intent = intent
            self.confidence = confidence
            self.at = at
        }
    }

    public let config: AssistantConfig
    public private(set) var mode: AssistantMode = .idle
    public private(set) var history: [Turn] = []
    public private(set) var lastResponse: String = ""
    public private(set) var lastIntent: Intent?
    public private(set) var awakeUntil: Date?
    public var onResponse: ((String) -> Void)?
    public var onModeChange: ((AssistantMode) -> Void)?

    private let speech: SpeechOutput
    private let clock: () -> Date
    private let recognizer: IntentRecognizer
    private var actedNormalized: String?
    private var seenNormalized = ""
    private var seenCount = 0
    private var pendingSleep = false

    public init(speech: SpeechOutput, clock: @escaping () -> Date = Date.init,
                config: AssistantConfig = AssistantConfig()) {
        self.speech = speech
        self.clock = clock
        self.config = config
        self.recognizer = IntentRecognizer(threshold: config.confidenceThreshold)
    }

    public var isLowPower: Bool { mode == .idle }

    public var userTurnCount: Int {
        history.filter { $0.role == .user }.count
    }

    // Real-time partial transcript. Ignored in idle mode unless the wake phrase appears.
    public func receivePartial(_ text: String) {
        let now = clock()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if mode == .idle {
            guard let remainder = WakePhrase.strip(trimmed) else { return }
            wake(now: now)
            handle(remainder: remainder, isFinal: false, now: now)
            return
        }

        var remainder = trimmed
        var woke = false
        if let stripped = WakePhrase.strip(trimmed) {
            woke = true
            remainder = stripped
            if mode == .speaking { interruptSpeech() }
        }

        if mode == .speaking {
            let recognized = recognizer.recognize(remainder.isEmpty ? "hey aegis" : remainder, lastIntent: lastIntent)
            if recognized.intent == .stop || recognized.intent == .sleep {
                process(recognized, text: remainder, now: now)
            } else if woke && !IntentRecognizer.normalize(remainder).isEmpty {
                handle(remainder: remainder, isFinal: false, now: now)
            }
            return
        }
        handle(remainder: remainder, isFinal: false, now: now)
    }

    // Completed transcript segment. Ends the current utterance.
    public func receiveFinal(_ text: String) {
        let now = clock()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { resetUtterance(); return }

        if mode == .idle {
            guard let remainder = WakePhrase.strip(trimmed) else {
                resetUtterance()
                return
            }
            wake(now: now)
            handle(remainder: remainder, isFinal: true, now: now)
            resetUtterance()
            return
        }

        var remainder = trimmed
        if let stripped = WakePhrase.strip(trimmed) {
            remainder = stripped
            if mode == .speaking { interruptSpeech() }
        }
        if mode == .speaking {
            let recognized = recognizer.recognize(remainder.isEmpty ? "hey aegis" : remainder, lastIntent: lastIntent)
            if recognized.intent == .stop || recognized.intent == .sleep {
                process(recognized, text: remainder, now: now)
            }
            resetUtterance()
            return
        }
        handle(remainder: remainder, isFinal: true, now: now)
        resetUtterance()
    }

    // Immediate stop and cancellation: halts speech, discards pending input and enters idle.
    public func stop() {
        pendingSleep = false
        if speech.isSpeaking || mode == .speaking { speech.stop() }
        resetUtterance()
        awakeUntil = nil
        lastResponse = "Stopped"
        append(.system, text: "Stopped", at: clock())
        setMode(.idle)
    }

    public func enterIdle() {
        guard mode != .idle else { return }
        pendingSleep = false
        if mode == .speaking {
            if speech.isSpeaking { speech.stop() }
        }
        resetUtterance()
        awakeUntil = nil
        lastIntent = nil
        append(.system, text: "Idle", at: clock())
        setMode(.idle)
    }

    public func clearHistory() {
        history.removeAll()
    }

    // Call periodically. Returns true when the conversation timed out into idle.
    @discardableResult
    public func tick(now: Date? = nil) -> Bool {
        let current = now ?? clock()
        guard mode == .listening else { return false }
        guard let limit = awakeUntil, current >= limit else { return false }
        enterIdle()
        return true
    }

    // MARK: - Internal flow

    private func handle(remainder: String, isFinal: Bool, now: Date) {
        let normalized = IntentRecognizer.normalize(remainder)
        if normalized.isEmpty {
            if isFinal {
                process(RecognizedIntent(intent: .wake, confidence: 1.0), text: "hey aegis", now: now)
            }
            return
        }
        if let acted = actedNormalized, acted.hasPrefix(normalized) || normalized.hasPrefix(acted) {
            if isFinal { resetUtterance() }
            return
        }
        let recognized = recognizer.recognize(remainder, lastIntent: lastIntent)
        if !isFinal {
            if recognized.confidence >= config.partialConfidenceThreshold,
               recognized.intent != .unknown, recognized.intent != .question {
                process(recognized, text: remainder, now: now)
                return
            }
            if normalized == seenNormalized { seenCount += 1 } else { seenNormalized = normalized; seenCount = 1 }
            if seenCount >= 2, recognized.confidence >= config.confidenceThreshold,
               recognized.intent != .unknown, recognized.intent != .question {
                process(recognized, text: remainder, now: now)
            }
            return
        }
        process(recognized, text: remainder, now: now)
    }

    private func process(_ recognized: RecognizedIntent, text: String, now: Date) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        actedNormalized = IntentRecognizer.normalize(cleaned)
        switch recognized.intent {
        case .stop:
            append(.user, text: cleaned, intent: .stop, confidence: recognized.confidence, at: now)
            stop()
            return
        case .sleep:
            append(.user, text: cleaned, intent: .sleep, confidence: recognized.confidence, at: now)
            lastIntent = nil
            respond("Going to sleep. Say Hey AEGIS to wake me.", at: now, thenSleep: true)
            return
        default:
            break
        }
        append(.user, text: cleaned, intent: recognized.intent, confidence: recognized.confidence, at: now)
        if recognized.confidence < config.confidenceThreshold, recognized.intent != .wake {
            respond(Self.clarification, at: now)
            return
        }
        lastIntent = recognized.intent
        respond(responseText(for: recognized.intent), at: now)
    }

    private func respond(_ text: String, at now: Date, thenSleep: Bool = false) {
        let clipped = String(text.prefix(config.maxSpeechCharacters))
        lastResponse = clipped
        append(.assistant, text: clipped, at: now)
        awakeUntil = now.addingTimeInterval(config.idleTimeout)
        pendingSleep = thenSleep
        onResponse?(clipped)
        setMode(.speaking)
        speech.speak(clipped, rate: config.speechRate) { [weak self] completed in
            self?.speechFinished(completed)
        }
    }

    private func speechFinished(_ completed: Bool) {
        guard mode == .speaking, completed else { return }
        if pendingSleep {
            pendingSleep = false
            enterIdle()
            return
        }
        setMode(.listening)
        awakeUntil = clock().addingTimeInterval(config.idleTimeout)
    }

    private func interruptSpeech() {
        guard mode == .speaking else { return }
        pendingSleep = false
        if speech.isSpeaking { speech.stop() }
        append(.system, text: "Speech interrupted", at: clock())
        setMode(.listening)
        awakeUntil = clock().addingTimeInterval(config.idleTimeout)
    }

    private func wake(now: Date) {
        resetUtterance()
        awakeUntil = now.addingTimeInterval(config.idleTimeout)
        append(.system, text: "Wake phrase detected", at: now)
        setMode(.listening)
    }

    private func resetUtterance() {
        actedNormalized = nil
        seenNormalized = ""
        seenCount = 0
    }

    private func setMode(_ next: AssistantMode) {
        guard mode != next else { return }
        mode = next
        onModeChange?(next)
    }

    private func append(_ role: Role, text: String, intent: Intent? = nil,
                        confidence: Double? = nil, at: Date) {
        history.append(Turn(role: role, text: text, intent: intent, confidence: confidence, at: at))
        if history.count > config.maxHistoryTurns {
            history.removeFirst(history.count - config.maxHistoryTurns)
        }
    }

    private static let clarification = "I did not understand that. I can answer local commands like time, date, status and history. This module runs offline and does not call a model."

    private func responseText(for intent: Intent) -> String {
        switch intent {
        case .wake:
            return "Yes?"
        case .greeting:
            return "Hello. AEGIS voice core is ready locally."
        case .help:
            return "Say Hey AEGIS, then ask: what time is it, what is the date, status, or conversation history. Say stop to interrupt me, or go to sleep to save power."
        case .time:
            return "It is \(Self.formatTime(clock()))."
        case .date:
            return "Today is \(Self.formatDate(clock()))."
        case .status:
            return "AEGIS voice core is running locally. \(userTurnCount) spoken requests are in memory. This module uses no network and no model."
        case .history:
            let recent = history.filter { $0.role == .user && $0.intent != .history }.suffix(3).map(\.text)
            return recent.isEmpty ? "No conversation history yet." : "Recent requests: " + recent.joined(separator: "; ") + "."
        case .stop:
            return ""
        case .sleep:
            return "Going to sleep. Say Hey AEGIS to wake me."
        case .question, .unknown:
            return Self.clarification
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        return formatter
    }()

    private static func formatTime(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    private static func formatDate(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }
}

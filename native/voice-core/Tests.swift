import Foundation

// Isolated tests. No microphone, audio device, network, or external model is used.

final class ManualSpeechOutput: SpeechOutput {
    private(set) var spoken: [String] = []
    private(set) var isSpeaking = false
    private var handler: ((Bool) -> Void)?
    var stopCount = 0

    func speak(_ text: String, rate: Float, completion: @escaping (Bool) -> Void) {
        spoken.append(text)
        isSpeaking = true
        handler = completion
    }

    func stop() {
        stopCount += 1
        guard isSpeaking else { return }
        isSpeaking = false
        let completion = handler
        handler = nil
        completion?(false)
    }

    func finish() {
        guard isSpeaking else { return }
        isSpeaking = false
        let completion = handler
        handler = nil
        completion?(true)
    }
}

struct TestClock {
    var now: Date
    mutating func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@main struct Tests {
    static func check(_ condition: Bool, _ message: String) {
        if !condition { fatalError("FAIL — \(message)") }
    }

    static func main() {
        wakeTests()
        intentTests()
        realtimeAndContextTests()
        interruptTests()
        sleepAndIdleTests()
        historyTests()
        print("PASS — wake phrase, intent/confidence, partials, context, barge-in, stop, sleep/idle, history")
    }

    static func wakeTests() {
        check(WakePhrase.strip("Hey AEGIS, what time is it?") == "what time is it?", "wake phrase strips case and punctuation")
        check(WakePhrase.strip("hey aegiss") == "", "wake phrase tolerates one spelling edit")
        check(WakePhrase.strip("please hey aegis check status") == "check status", "wake phrase can appear later")
        check(WakePhrase.strip("hey") == nil, "missing name does not wake")
        check(WakePhrase.strip("aegis") == nil, "name alone does not wake")
        check(WakePhrase.strip("they aegis") == nil, "similar first word does not wake")
        check(WakePhrase.strip("hey again") == nil, "other second word does not wake")
        check(WakePhrase.strip("hey aegis") == "", "wake phrase alone returns empty remainder")
        check(WakePhrase.contains("HEY, Aegis!"), "contains matches wake phrase")
    }

    static func intentTests() {
        let recognizer = IntentRecognizer(threshold: 0.7)
        let stop = recognizer.recognize("Stop talking now")
        check(stop.intent == .stop && stop.confidence >= 0.95, "stop intent is high confidence")
        let time = recognizer.recognize("What time is it?")
        check(time.intent == .time && time.confidence >= 0.9, "time intent is high confidence")
        let date = recognizer.recognize("what's the date")
        check(date.intent == .date, "date intent matches contracted form")
        let sleep = recognizer.recognize("go to sleep")
        check(sleep.intent == .sleep, "sleep intent")
        let history = recognizer.recognize("what did I say?")
        check(history.intent == .history, "history intent beats question fallback")
        let question = recognizer.recognize("Tell me about the weather?")
        check(question.intent == .question && question.confidence < 0.7, "question fallback is below threshold")
        let unknown = recognizer.recognize("banana")
        check(unknown.intent == .unknown && unknown.confidence < 0.3, "unknown has low confidence")
        check(time.confidence > question.confidence && question.confidence > unknown.confidence, "confidence ordering")
        check(recognizer.recognize("stopwatch").intent == .unknown, "token boundary prevents false stop match")
        check(recognizer.recognize("what about tomorrow", lastIntent: .time).intent == .date, "context resolves tomorrow follow-up")
        let again = recognizer.recognize("again", lastIntent: .time)
        check(again.intent == .time && again.confidence >= 0.9, "context resolves again follow-up")
        check(recognizer.recognize("again").intent == .unknown, "again without context is unknown")
    }

    static func realtimeAndContextTests() {
        let clock = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let speech = ManualSpeechOutput()
        let assistant = VoiceAssistant(speech: speech, clock: { clock.now },
                                       config: AssistantConfig(idleTimeout: 30))
        check(assistant.mode == .idle && assistant.isLowPower, "starts in low-power idle")

        assistant.receivePartial("what time is it")
        check(assistant.mode == .idle && speech.spoken.isEmpty && assistant.history.isEmpty,
              "idle ignores speech without the wake phrase")

        assistant.receivePartial("hey ae")
        check(assistant.mode == .idle, "incomplete wake phrase does not wake")

        assistant.receivePartial("hey aegis")
        check(assistant.mode == .listening && speech.spoken.isEmpty,
              "complete wake phrase wakes silently during partial transcript")

        assistant.receiveFinal("hey aegis")
        check(speech.spoken == ["Yes?"] && assistant.mode == .speaking, "wake phrase alone prompts")
        speech.finish()
        check(assistant.mode == .listening, "returns to listening after speech")

        assistant.receivePartial("what time is it")
        check(speech.spoken.last?.hasPrefix("It is ") == true && assistant.mode == .speaking,
              "confident partial command is answered in real time")
        let count = speech.spoken.count
        assistant.receivePartial("what time is it right now")
        check(speech.spoken.count == count, "growing partial is not answered twice")
        assistant.receiveFinal("what time is it right now")
        check(speech.spoken.count == count, "final transcript of handled partial is not repeated")
        speech.finish()

        assistant.receiveFinal("what is the date")
        check(speech.spoken.last?.hasPrefix("Today is ") == true,
              "continuous context accepts a request without the wake phrase")
        speech.finish()

        assistant.receiveFinal("again")
        check(speech.spoken.last?.hasPrefix("Today is ") == true,
              "follow-up reuses the last intent")
        speech.finish()

        assistant.receiveFinal("what about tomorrow")
        check(speech.spoken.last?.hasPrefix("Today is ") == true,
              "tomorrow follow-up resolves in context")
        speech.finish()

        assistant.receiveFinal("conversation history")
        check(speech.spoken.last?.contains("Recent requests:") == true &&
              speech.spoken.last?.contains("what is the date") == true,
              "history intent reads in-memory requests")
        speech.finish()

        // Low-confidence partial waits for the final transcript.
        let quietClock = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let quietSpeech = ManualSpeechOutput()
        let quiet = VoiceAssistant(speech: quietSpeech, clock: { quietClock.now })
        quiet.receivePartial("hey aegis what is love")
        check(quiet.mode == .listening && quietSpeech.spoken.isEmpty,
              "low-confidence partial waits for final")
        quiet.receiveFinal("hey aegis what is love")
        check(quietSpeech.spoken.last?.contains("I did not understand") == true,
              "low-confidence final gets an explicit clarification")
        quietSpeech.finish()

        let unknownClock = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let unknownSpeech = ManualSpeechOutput()
        let unknown = VoiceAssistant(speech: unknownSpeech, clock: { unknownClock.now })
        unknown.receiveFinal("hey aegis banana")
        check(unknownSpeech.spoken.last?.contains("I did not understand") == true,
              "unknown intent gets clarification")
    }

    static func interruptTests() {
        let clock = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let speech = ManualSpeechOutput()
        let assistant = VoiceAssistant(speech: speech, clock: { clock.now })
        assistant.receivePartial("hey aegis what time is it")
        check(assistant.mode == .speaking && speech.isSpeaking, "wake plus request starts speech")
        let spokenCount = speech.spoken.count
        assistant.receivePartial("hey aegis stop")
        check(speech.stopCount == 1 && !speech.isSpeaking, "stop word interrupts speech immediately")
        check(assistant.mode == .idle && assistant.isLowPower, "stop returns to low-power idle")
        check(speech.spoken.count == spokenCount, "stop is never spoken")
        check(assistant.history.contains { $0.role == .user && $0.intent == .stop }, "stop is recorded")

        let clock2 = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let speech2 = ManualSpeechOutput()
        let barge = VoiceAssistant(speech: speech2, clock: { clock2.now })
        barge.receivePartial("hey aegis what time is it")
        check(barge.mode == .speaking, "first response is speaking")
        let before = speech2.spoken.count
        barge.receivePartial("hey aegis what is the date")
        check(speech2.stopCount == 1, "wake phrase during speech interrupts it")
        check(barge.mode == .speaking && speech2.spoken.last?.hasPrefix("Today is ") == true,
              "barge-in answers the new request")
        check(speech2.spoken.count == before + 1, "only the new answer is spoken")
        speech2.finish()
        barge.receiveFinal("status")
        check(barge.mode == .speaking, "status response speaking")
        barge.stop()
        check(barge.mode == .idle && !speech2.isSpeaking && speech2.stopCount == 2,
              "public stop cancels speech and returns to idle")

        let clock3 = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let speech3 = ManualSpeechOutput()
        let cancel = VoiceAssistant(speech: speech3, clock: { clock3.now })
        cancel.receivePartial("hey aegis what time is it")
        cancel.receiveFinal("cancel")
        check(cancel.mode == .idle && speech3.stopCount == 1, "final cancel interrupts speech")
        check(cancel.lastResponse == "Stopped", "stop leaves a local status without speaking it")
    }

    static func sleepAndIdleTests() {
        var clock = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let speech = ManualSpeechOutput()
        let assistant = VoiceAssistant(speech: speech, clock: { clock.now },
                                       config: AssistantConfig(idleTimeout: 30))
        assistant.receiveFinal("hey aegis go to sleep")
        check(assistant.mode == .speaking && speech.spoken.last?.contains("Going to sleep") == true,
              "sleep is acknowledged before idling")
        speech.finish()
        check(assistant.mode == .idle && assistant.isLowPower, "sleep enters low-power idle after speech")

        assistant.receivePartial("what time is it")
        check(assistant.mode == .idle && speech.spoken.count == 1, "idle ignores speech without wake")
        assistant.receivePartial("hey aegis status")
        check(assistant.mode == .speaking && speech.spoken.last?.contains("running locally") == true,
              "wake plus command in one partial answers from idle")
        speech.finish()

        clock.advance(31)
        check(assistant.tick() == true, "conversation times out after inactivity")
        check(assistant.mode == .idle && assistant.isLowPower, "timeout enters low-power idle")
        check(assistant.tick() == false, "idle tick is a no-op")

        // Speaking never times out.
        var clock2 = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let speech2 = ManualSpeechOutput()
        let speaking = VoiceAssistant(speech: speech2, clock: { clock2.now },
                                      config: AssistantConfig(idleTimeout: 30))
        speaking.receiveFinal("hey aegis help")
        clock2.advance(120)
        check(speaking.tick() == false && speaking.mode == .speaking, "audio playback keeps the session awake")
        speech2.finish()
        check(speaking.tick() == false, "speech completion resets the idle window")
        clock2.advance(31)
        check(speaking.tick() == true && speaking.mode == .idle, "idle starts after speech and timeout")
    }

    static func historyTests() {
        let clock = TestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let speech = ManualSpeechOutput()
        let assistant = VoiceAssistant(speech: speech, clock: { clock.now },
                                       config: AssistantConfig(maxHistoryTurns: 5))
        assistant.receivePartial("hey aegis")
        for _ in 0..<6 {
            assistant.receiveFinal("status")
            speech.finish()
        }
        check(assistant.history.count == 5, "history is bounded in memory")
        check(assistant.userTurnCount >= 2 && assistant.userTurnCount <= 5, "user turns fit the bounded history")
        check(speech.spoken.filter { $0.contains("running locally") }.count == 6, "all six requests were processed")
        check(assistant.history.last?.role == .assistant, "history keeps the latest exchange")
        assistant.clearHistory()
        check(assistant.history.isEmpty, "clearHistory empties memory")
    }
}

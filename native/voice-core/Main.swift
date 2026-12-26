import Foundation

// Interactive harness for manual checks. It reads transcript text from stdin,
// so it needs no microphone permission. Example:
//   partial hey aegis what time is it
//   final hey aegis what time is it
//   stop
//   quit

@main struct VoiceCoreCLI {
    static func main() {
        let silent = CommandLine.arguments.dropFirst().contains("--silent")
        let speech: SpeechOutput = silent ? SilentSpeechOutput() : SystemSpeechOutput()
        let assistant = VoiceAssistant(speech: speech)
        assistant.onResponse = { print("AEGIS: \($0)") }
        assistant.onModeChange = { print("[mode] \($0.rawValue)") }

        print("AEGIS voice core (\(silent ? "silent" : "macOS say")). Lines: partial <text>, final <text>, tick <seconds>, stop, sleep, history, quit")
        while let line = readLine() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed == "quit" { break }
            if trimmed == "stop" { assistant.stop(); print("[stopped]"); continue }
            if trimmed == "sleep" { assistant.enterIdle(); print("[idle]"); continue }
            if trimmed == "history" {
                for turn in assistant.history {
                    let intent = turn.intent.map { " (\($0.rawValue))" } ?? ""
                    print("\(turn.role.rawValue): \(turn.text)\(intent)")
                }
                continue
            }
            if trimmed.hasPrefix("partial ") {
                assistant.receivePartial(String(trimmed.dropFirst(8)))
                continue
            }
            if trimmed.hasPrefix("final ") {
                assistant.receiveFinal(String(trimmed.dropFirst(6)))
                continue
            }
            if trimmed.hasPrefix("tick") {
                let rest = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
                let seconds = TimeInterval(rest) ?? 0
                let expired = assistant.tick(now: Date().addingTimeInterval(seconds))
                print(expired ? "[idle]" : "[awake]")
                continue
            }
            print("unknown line: \(trimmed)")
        }
        assistant.stop()
    }
}

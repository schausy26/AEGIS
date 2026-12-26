import Foundation

// Local speech output boundary. SystemSpeechOutput uses the installed macOS
// `say` command through stdin only: no shell, no arguments from user text, no
// network and no voice download. stop() cancels the current utterance.

public protocol SpeechOutput: AnyObject {
    var isSpeaking: Bool { get }
    func speak(_ text: String, rate: Float, completion: @escaping (Bool) -> Void)
    func stop()
}

public final class SystemSpeechOutput: SpeechOutput {
    private final class Session {
        let process = Process()
        var stopRequested = false
    }

    private var current: Session?
    public private(set) var isSpeaking = false

    public init() {}

    public func speak(_ text: String, rate: Float, completion: @escaping (Bool) -> Void) {
        cancelCurrent()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { completion(true); return }

        let session = Session()
        let task = session.process
        task.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        let wordsPerMinute = Int(max(90, min(300, rate)))
        // Text is written to stdin (-f -); it never becomes a command argument.
        task.arguments = ["-r", String(wordsPerMinute), "-f", "-"]
        let input = Pipe()
        task.standardInput = input
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        current = session
        isSpeaking = true

        task.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.current === session else { return }
                self.current = nil
                self.isSpeaking = false
                completion(!session.stopRequested && finished.terminationStatus == 0)
            }
        }
        do {
            try task.run()
        } catch {
            current = nil
            isSpeaking = false
            completion(false)
            return
        }
        let data = Data((trimmed + "\n").utf8)
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async {
            writer.write(data)
            try? writer.close()
        }
    }

    // Requests cancellation. The interrupted utterance does not report completion.
    public func stop() {
        cancelCurrent()
    }

    private func cancelCurrent() {
        guard let session = current else { return }
        session.stopRequested = true
        current = nil
        isSpeaking = false
        if session.process.isRunning { session.process.terminate() }
    }
}

// Used for tests and `--silent` runs. Reports completion at once.
public final class SilentSpeechOutput: SpeechOutput {
    public private(set) var spoken: [String] = []
    public var isSpeaking: Bool { false }

    public init() {}

    public func speak(_ text: String, rate: Float, completion: @escaping (Bool) -> Void) {
        spoken.append(text)
        completion(true)
    }

    public func stop() {}
}

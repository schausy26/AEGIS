import Foundation

struct SyntheticConversationExchange: Codable, Equatable {
    let user: String
    let assistant: String

    var byteCount: Int { user.utf8.count + assistant.utf8.count }
}

enum SyntheticConversationContext {
    static let textBytes = 1_024
    static let historyBytes = 4_096
    static let maxExchanges = 4
    static let inputTokens = 768
    static let replyBytes = 96
    // The pilot's pinned runner generation cap. The deterministic console does
    // not load a model, so this value is shown for reference only.
    static let replyTokens = 96

    // Use one token per UTF-8 byte for this synthetic test adapter. Reserve
    // room for the system text and Harmony role framing before admitting text.
    // A live candidate must validate the formatted input with the pinned tokenizer.
    private static let envelopeTokens = 220
    private static let exchangeFramingTokens = 80

    static func validText(_ text: String) -> Bool {
        text.utf8.count <= textBytes &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !text.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
            } &&
            !text.contains("<|") && !text.contains("|>")
    }

    static func validReply(_ text: String) -> Bool {
        validText(text) && text.utf8.count <= replyBytes
    }

    static func fits(_ history: [SyntheticConversationExchange], prompt: String) -> Bool {
        let bytes = history.reduce(0) { $0 + $1.byteCount }
        return history.count <= maxExchanges && bytes <= historyBytes &&
            envelopeTokens + history.count * exchangeFramingTokens + bytes + prompt.utf8.count <= inputTokens
    }

    static func suffix(_ history: [SyntheticConversationExchange], fitting prompt: String) -> [SyntheticConversationExchange] {
        var history = history
        while !history.isEmpty && !fits(history, prompt: prompt) { history.removeFirst() }
        return history
    }
}

struct SyntheticInferenceBudget {
    static let callerSeconds = 45
    static let authenticationSeconds = 3
    static let startupSeconds = 25
    static let generationSeconds = 5
    static let cleanupSeconds = 8
    static let responseSeconds = 2
    static let callerMarginSeconds = 2

    let callerDeadline: DispatchTime

    var backendDeadline: DispatchTime {
        minus(Self.callerMarginSeconds, from: callerDeadline)
    }

    var cleanupDeadline: DispatchTime {
        minus(Self.responseSeconds, from: backendDeadline)
    }

    private var workDeadline: DispatchTime {
        minus(Self.cleanupSeconds, from: cleanupDeadline)
    }

    func startupDeadline(from start: DispatchTime) -> DispatchTime {
        min(workDeadline, start + .seconds(Self.startupSeconds))
    }

    func generationDeadline(from start: DispatchTime) -> DispatchTime {
        min(workDeadline, start + .seconds(Self.generationSeconds))
    }

    private func minus(_ seconds: Int, from time: DispatchTime) -> DispatchTime {
        let reserve = UInt64(seconds) * 1_000_000_000
        return DispatchTime(uptimeNanoseconds: time.uptimeNanoseconds - min(time.uptimeNanoseconds, reserve))
    }
}

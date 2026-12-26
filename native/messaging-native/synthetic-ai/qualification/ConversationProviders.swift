import Foundation

// Development-only deterministic providers. None of these access a model,
// the Messages database, the network or the file system.
enum ProviderError: Error {
    case unavailable, cancelled, timeout, cleanupFailure
}

enum ProviderStatus: String {
    case available = "enabled"
    case failureFixture = "failure-fixture"
    case planned = "planned"
}

protocol SimulatedProvider {
    var id: String { get }
    var name: String { get }
    var summary: String { get }
    var status: ProviderStatus { get }
    func respond(to prompt: String, history: [SyntheticConversationExchange],
                 budget: SyntheticInferenceBudget) throws -> String
}

struct DeterministicProvider: SimulatedProvider {
    let id: String
    let name: String
    let summary: String
    let status: ProviderStatus
    let answer: (String, [SyntheticConversationExchange], SyntheticInferenceBudget) throws -> String

    func respond(to prompt: String, history: [SyntheticConversationExchange],
                 budget: SyntheticInferenceBudget) throws -> String {
        try answer(prompt, history, budget)
    }
}

enum SimulatedProviders {
    static let defaultID = "fixture"

    static let all: [SimulatedProvider] = [
        DeterministicProvider(id: "fixture", name: "Deterministic fixture",
            summary: "Fixed synthetic replies. Recalls the fixture phrase from context.",
            status: .available, answer: { prompt, history, _ in
                SyntheticMessagingRoute.mockReply(prompt, history: history)
            }),
        DeterministicProvider(id: "recall", name: "Memory recall fixture",
            summary: "Answers only from the upcoming bounded context snapshot.",
            status: .available, answer: { prompt, history, _ in
                SyntheticMessagingRoute.mockReply(prompt, history: history)
            }),
        DeterministicProvider(id: "fixed", name: "Fixed response",
            summary: "Always returns one short deterministic sentence.",
            status: .available, answer: { _, _, _ in "Synthetic reply." }),
        DeterministicProvider(id: "invalid", name: "Invalid response fixture",
            summary: "Returns text with a rejected separator to show response validation.",
            status: .failureFixture, answer: { _, _, _ in "value\u{2028}rejected" }),
        DeterministicProvider(id: "oversized", name: "Oversized response fixture",
            summary: "Returns 97 UTF-8 bytes to show the independent reply byte cap.",
            status: .failureFixture, answer: { _, _, _ in
                String(repeating: "\u{e9}", count: 48) + "!"
            }),
        DeterministicProvider(id: "unavailable", name: "Provider unavailable fixture",
            summary: "Throws before any answer to show a provider failure.",
            status: .failureFixture, answer: { _, _, _ in throw ProviderError.unavailable }),
        DeterministicProvider(id: "timeout", name: "Generation timeout fixture",
            summary: "Throws a deadline error to show the route failure category.",
            status: .failureFixture, answer: { _, _, _ in throw ProviderError.timeout }),
        DeterministicProvider(id: "cancelled", name: "Cancelled provider fixture",
            summary: "Throws a cancellation error to show the failure category.",
            status: .failureFixture, answer: { _, _, _ in throw ProviderError.cancelled }),
        DeterministicProvider(id: "delayed", name: "Delayed response fixture",
            summary: "Waits 300 ms to exercise pending requests and late results.",
            status: .failureFixture, answer: { _, _, _ in
                usleep(300_000)
                return "Synthetic reply."
            }),
        DeterministicProvider(id: "cleanup-failure", name: "Cleanup failure fixture",
            summary: "Reports only a cleanup category. Real cleanup needs the signed suite.",
            status: .failureFixture, answer: { _, _, _ in throw ProviderError.cleanupFailure }),
        DeterministicProvider(id: "local-inference", name: "Approved local model (planned)",
            summary: "Disabled. Needs a separately approved guarded runner.",
            status: .planned, answer: { _, _, _ in throw ProviderError.unavailable }),
    ]

    static func provider(id: String) -> SimulatedProvider? {
        all.first { $0.id == id }
    }

    static func category(_ error: Error) -> String {
        switch error {
        case ProviderError.unavailable: return "unavailable"
        case ProviderError.cancelled: return "cancelled"
        case ProviderError.timeout: return "timeout"
        case ProviderError.cleanupFailure: return "cleanup_failure"
        default: return "other"
        }
    }
}

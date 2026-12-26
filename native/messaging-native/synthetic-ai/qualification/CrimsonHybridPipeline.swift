import Foundation

// Phase 3.1 experimental hybrid interpretation pipeline.
// Disabled by default and not wired into the production messaging route or the
// developer console. The deterministic layer runs first and stays authoritative
// for dates, teachers, context, permissions, authentication, replay protection,
// enrollment confirmation and tool execution. Model output is bounded, schema
// checked and routed only through the deterministic interpretation router.

struct CrimsonHybridConfiguration: Equatable {
    let enabled: Bool
    let maxConcurrentCalls: Int
    let maxQueuedCallers: Int
    let timeoutSeconds: TimeInterval
    let maxContextBytes: Int
    let maxHistoryTurns: Int

    /// Default configuration: inference is off.
    static let disabled = CrimsonHybridConfiguration(enabled: false)

    init(enabled: Bool = false,
         maxConcurrentCalls: Int = 1,
         maxQueuedCallers: Int = 2,
         timeoutSeconds: TimeInterval = 5.0,
         maxContextBytes: Int = 4_096,
         maxHistoryTurns: Int = 4) {
        self.enabled = enabled
        self.maxConcurrentCalls = max(1, min(maxConcurrentCalls, 4))
        self.maxQueuedCallers = max(0, min(maxQueuedCallers, 8))
        self.timeoutSeconds = max(0.1, min(timeoutSeconds, 5.0))
        self.maxContextBytes = max(512, min(maxContextBytes, 4_096))
        self.maxHistoryTurns = max(0, min(maxHistoryTurns, 4))
    }
}

struct CrimsonHybridOutcome {
    let reply: String
    let modelCalled: Bool
    let usedModel: Bool
    let fallback: Bool
    let fallbackReason: String?
    let error: LocalInferenceError?
    let metrics: StructuredInferenceMetrics?
}

/// Small bounded admission gate. At most `maxConcurrentCalls` model requests
/// run at once and at most `maxQueuedCallers` wait. Further callers are
/// rejected immediately so the caller can use the deterministic fallback.
private final class InferenceAdmissionGate {
    private let condition = NSCondition()
    private let maxConcurrent: Int
    private let maxQueued: Int
    private var active = 0
    private var queued = 0

    init(maxConcurrent: Int, maxQueued: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.maxQueued = max(0, maxQueued)
    }

    func acquire(until deadline: Date) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        if active < maxConcurrent {
            active += 1
            return true
        }
        guard queued < maxQueued else { return false }
        queued += 1
        while active >= maxConcurrent {
            if Date() >= deadline || !condition.wait(until: deadline) {
                queued -= 1
                return false
            }
        }
        queued -= 1
        active += 1
        return true
    }

    func release() {
        condition.lock()
        active = max(0, active - 1)
        condition.broadcast()
        condition.unlock()
    }
}

private final class DeadlineFlag {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

final class CrimsonHybridPipeline {
    let configuration: CrimsonHybridConfiguration
    let fallbackReply: String
    private let interpreter: CrimsonLocalInterpreter?
    private let gate: InferenceAdmissionGate
    private let clock: () -> Date

    init(configuration: CrimsonHybridConfiguration = .disabled,
         provider: LocalInferenceProvider? = nil,
         fallbackReply: String = "Synthetic reply.",
         clock: @escaping () -> Date = Date.init) {
        self.configuration = configuration
        self.fallbackReply = SyntheticConversationContext.validReply(fallbackReply)
            ? fallbackReply : "Synthetic reply."
        self.clock = clock
        if configuration.enabled, let provider {
            self.interpreter = CrimsonLocalInterpreter(provider: provider)
        } else {
            self.interpreter = nil
        }
        self.gate = InferenceAdmissionGate(maxConcurrent: configuration.maxConcurrentCalls,
                                           maxQueued: configuration.maxQueuedCallers)
    }

    func turn(prompt: String,
              history: [SyntheticConversationExchange],
              budget: SyntheticInferenceBudget,
              deterministic: (String, [SyntheticConversationExchange]) -> CrimsonRouteDecision,
              active: () -> CrimsonQueryContext?,
              record: (String, String, CrimsonQueryContext?, Bool) -> Void,
              perform: CrimsonResponder.Perform,
              cancellation: InferenceCancellation = InferenceCancellation())
        -> CrimsonHybridOutcome {
        switch deterministic(prompt, history) {
        case .reply(let reply):
            return deterministicOutcome(reply)
        case .malformed:
            return deterministicOutcome("MALFORMED")
        case .notCrimson:
            break
        }

        // Disabled by default: the model is never constructed or called.
        guard configuration.enabled, let interpreter else {
            return CrimsonHybridOutcome(reply: fallbackReply, modelCalled: false,
                                        usedModel: false, fallback: false,
                                        fallbackReason: "disabled", error: nil, metrics: nil)
        }
        guard CrimsonNaturalLanguage.mayBeCrimson(prompt) else {
            return CrimsonHybridOutcome(reply: fallbackReply, modelCalled: false,
                                        usedModel: false, fallback: false,
                                        fallbackReason: "ineligible", error: nil, metrics: nil)
        }
        guard cancellation.isCancelled == false else {
            return fallbackOutcome(reason: "cancelled", error: .cancelled, metrics: nil)
        }
        guard prompt.utf8.count <= configuration.maxContextBytes else {
            return fallbackOutcome(reason: "context_budget", error: .requestTooLarge, metrics: nil)
        }

        let deadline = Date().addingTimeInterval(configuration.timeoutSeconds)
        guard gate.acquire(until: deadline) else {
            return fallbackOutcome(reason: "backpressure", error: nil, metrics: nil)
        }
        defer { gate.release() }

        let timedOut = DeadlineFlag()
        let watchdog = DispatchWorkItem {
            if Date() >= deadline {
                timedOut.set()
                cancellation.cancel()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + configuration.timeoutSeconds,
                                                       execute: watchdog)
        defer { watchdog.cancel() }

        let activeContext = active()
        let result = interpreter.interpret(
            prompt: prompt, active: activeContext,
            history: Array(history.suffix(configuration.maxHistoryTurns)),
            clock: clock(), cancellation: cancellation,
            maxPayloadBytes: configuration.maxContextBytes,
            maxHistoryTurns: configuration.maxHistoryTurns,
            timeoutSeconds: configuration.timeoutSeconds)

        switch result {
        case .failure(let error):
            let reason = (error == .cancelled && timedOut.isSet) ? "timeout" : error.category
            return fallbackOutcome(reason: reason, error: error, metrics: nil)
        case .success(let response):
            guard Self.modelFieldsSupported(response.interpretation, prompt: prompt,
                                            clock: clock()) else {
                return fallbackOutcome(reason: "ungrounded_model_fields", error: nil,
                                       metrics: response.metrics)
            }
            let decision = CrimsonInterpretationRouter.route(
                response.interpretation, active: activeContext, clock: clock(),
                budget: budget, perform: perform)
            // A watchdog that fired during a successful call still counts as a
            // bounded timeout; do not accept late model output.
            if timedOut.isSet {
                return fallbackOutcome(reason: "timeout", error: .timeout,
                                       metrics: response.metrics)
            }
            switch decision.decision {
            case .reply(let reply):
                let bounded = CrimsonLookup.finalize(reply)
                record(prompt, bounded, decision.context, decision.context == nil)
                return CrimsonHybridOutcome(reply: bounded, modelCalled: true,
                                            usedModel: true, fallback: false,
                                            fallbackReason: nil, error: nil,
                                            metrics: response.metrics)
            case .notCrimson, .malformed:
                return fallbackOutcome(reason: "rejected_interpretation", error: nil,
                                       metrics: response.metrics)
            }
        }
    }

    private func deterministicOutcome(_ reply: String) -> CrimsonHybridOutcome {
        CrimsonHybridOutcome(reply: reply, modelCalled: false, usedModel: false,
                             fallback: false, fallbackReason: nil, error: nil, metrics: nil)
    }

    private func fallbackOutcome(reason: String, error: LocalInferenceError?,
                                 metrics: StructuredInferenceMetrics?) -> CrimsonHybridOutcome {
        CrimsonHybridOutcome(reply: fallbackReply, modelCalled: true, usedModel: false,
                             fallback: true, fallbackReason: reason, error: error,
                             metrics: metrics)
    }

    /// Model fields must be grounded in the synthetic prompt. Dates are checked
    /// by the deterministic clock; typos are left to deterministic resolution.
    static func modelFieldsSupported(_ interpretation: CrimsonInterpretation,
                                     prompt: String, clock: Date) -> Bool {
        let tokens = Set(CrimsonNaturalLanguage.cleanedTokens(
            CrimsonNaturalLanguage.normalize(prompt)))
        if !interpretation.teacher.isEmpty && !tokens.contains(interpretation.teacher) {
            return false
        }
        if !interpretation.title.isEmpty {
            for token in interpretation.title.split(separator: " ") {
                if !tokens.contains(String(token)) { return false }
            }
        }
        if !interpretation.date.isEmpty &&
            !CrimsonNaturalLanguage.hasDateEvidence(prompt, clock: clock) {
            return false
        }
        return true
    }
}

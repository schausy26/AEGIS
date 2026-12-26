import Foundation

/// The bounded route runs with an injected responder and submission adapter.
/// Production Fixed Ping does not compile this route.
final class SyntheticMessagingRoute {
    enum Event: String {
        case unauthorized, ignored, askDisabled, malformed, duplicate, admissionFailed
        case pingSimulated, askScheduled, askBusy, askExpired, lateResultDiscarded
        case mockFailed, invalidReply, replayInvalidated, askSimulated, contextReset
        case contextInvalidated, deliveryFailed, deliveryUncertain
    }

    enum Submission { case submitted, failed, unknown }

    static let byteLimit = SyntheticConversationContext.textBytes
    static let recallPrompt = "Recall the fixture phrase."
    static let rememberPrefix = "Remember fixture phrase "

    static func mockReply(_ prompt: String, history: [SyntheticConversationExchange] = []) -> String {
        if prompt == recallPrompt {
            if let exchange = history.last(where: { $0.user.hasPrefix(rememberPrefix) }) {
                return String(exchange.user.dropFirst(rememberPrefix.count))
            }
            return "No fixture phrase."
        }
        return "Synthetic reply."
    }

    private static let askPrefix = "AEGIS ASK "
    private static let reset = "AEGIS ASK RESET"

    private struct Request {
        let chat: String
        let prompt: String
        let epoch: UUID
        let deadline: DispatchTime
        var expired = false
    }

    private let routing = DispatchQueue(label: "aegis.synthetic.messaging.route")
    private let inference = DispatchQueue(label: "aegis.synthetic.messaging.mock")
    private let deadlineTimer: DispatchSourceTimer
    private var active: Request?
    private var conversation: String?
    private var history: [SyntheticConversationExchange] = []
    private var epoch = UUID()
    private let approvedSender: String
    private let replay: ProtectedState
    private let askEnabled: Bool
    private let timeout: DispatchTimeInterval
    private let naturalLanguage: ((String) -> Bool)?
    private let respond: (String, [SyntheticConversationExchange], SyntheticInferenceBudget) throws -> String
    private let fakeSend: (_ recipient: String, _ body: String, _ deadline: DispatchTime?) -> Submission
    private let record: (Event) -> Void

    init(approvedSender: String, replay: ProtectedState, askEnabled: Bool = false,
         timeoutMilliseconds: Int = SyntheticInferenceBudget.callerSeconds * 1_000,
         naturalLanguage: ((String) -> Bool)? = nil,
         respond: @escaping (String, [SyntheticConversationExchange], SyntheticInferenceBudget) throws -> String = {
             prompt, history, _ in SyntheticMessagingRoute.mockReply(prompt, history: history)
         },
         fakeSend: @escaping (String, String, DispatchTime?) -> Submission,
         record: @escaping (Event) -> Void) {
        precondition((1...SyntheticInferenceBudget.callerSeconds * 1_000).contains(timeoutMilliseconds))
        self.approvedSender = approvedSender
        self.replay = replay
        self.askEnabled = askEnabled
        self.timeout = .milliseconds(timeoutMilliseconds)
        self.naturalLanguage = naturalLanguage
        self.respond = respond
        self.fakeSend = fakeSend
        self.record = record
        deadlineTimer = DispatchSource.makeTimerSource(queue: routing)
        deadlineTimer.setEventHandler { [weak self] in self?.expireActiveRequest() }
        deadlineTimer.schedule(deadline: .distantFuture)
        deadlineTimer.resume()
    }

    deinit { deadlineTimer.cancel() }

    /// A copy of the committed exchanges for display or tests. The route owns
    /// the only mutable context; callers cannot change it through this value.
    /// Never call this from the routing queue.
    func committedHistory() -> [SyntheticConversationExchange] {
        routing.sync { history }
    }

    func invalidateContext() {
        routing.sync { resetContext() }
    }

    func receive(_ message: MessageCandidate, receivedAt: DispatchTime = .now()) {
        routing.sync {
            guard let guid = MessagePolicy.authorizedGUID(message, approvedSender: approvedSender),
                  let chat = message.chatIdentifier else {
                record(.unauthorized)
                return
            }
            guard let body = message.body else {
                record(.malformed)
                return
            }
            if body.utf8.elementsEqual(MessagePolicy.command.utf8) {
                guard consume(guid) else { return }
                submit(MessagePolicy.reply, success: .pingSimulated)
                return
            }
            let prefixed = body.utf8.starts(with: Self.askPrefix.utf8)
            let natural = !prefixed && askEnabled &&
                (naturalLanguage?(body) ?? false)
            guard prefixed || natural else {
                record(.ignored)
                return
            }
            guard askEnabled else {
                record(.askDisabled)
                return
            }
            let bytes = prefixed
                ? body.utf8.dropFirst(Self.askPrefix.utf8.count)
                : body.utf8[...]
            guard bytes.count <= Self.byteLimit else {
                record(.malformed)
                return
            }
            let prompt = String(decoding: bytes, as: UTF8.self)
            guard SyntheticConversationContext.validText(prompt),
                  SyntheticConversationContext.fits([], prompt: prompt) else {
                record(.malformed)
                return
            }
            guard consume(guid) else { return }
            let deadline = receivedAt + timeout
            let now = DispatchTime.now()
            guard receivedAt <= now, now < deadline else {
                record(.askExpired)
                return
            }
            if body.utf8.elementsEqual(Self.reset.utf8) {
                resetContext()
                record(.contextReset)
                return
            }
            guard active == nil else {
                record(.askBusy)
                return
            }
            if conversation != chat {
                resetContext()
                conversation = chat
            }
            scheduleMock(prompt, chat: chat, deadline: deadline)
        }
    }

    private func consume(_ guid: String) -> Bool {
        do {
            if try replay.admit(guid: guid) { return true }
            record(.duplicate)
        } catch {
            record(.admissionFailed)
        }
        return false
    }

    private func resetContext() {
        history.removeAll()
        conversation = nil
        epoch = UUID()
    }

    private func scheduleMock(_ prompt: String, chat: String, deadline: DispatchTime) {
        active = Request(chat: chat, prompt: prompt, epoch: epoch, deadline: deadline)
        deadlineTimer.schedule(deadline: deadline)
        record(.askScheduled)
        let respond = self.respond
        let snapshot = SyntheticConversationContext.suffix(history, fitting: prompt)
        let budget = SyntheticInferenceBudget(callerDeadline: deadline)
        inference.async { [weak self] in
            let reply = DispatchTime.now() < deadline ? try? respond(prompt, snapshot, budget) : nil
            self?.routing.async { [weak self] in self?.complete(reply) }
        }
    }

    private func expireActiveRequest() {
        guard let request = active, !request.expired, DispatchTime.now() >= request.deadline else { return }
        // Keep the physical worker slot occupied until the callback drains.
        active?.expired = true
        record(.askExpired)
    }

    private func complete(_ reply: String?) {
        expireActiveRequest()
        guard let request = active else { return }
        defer {
            active = nil
            deadlineTimer.schedule(deadline: .distantFuture)
        }
        guard !request.expired else {
            record(.lateResultDiscarded)
            return
        }
        guard request.epoch == epoch, request.chat == conversation else {
            record(.contextInvalidated)
            return
        }
        guard let reply else {
            record(.mockFailed)
            return
        }
        guard SyntheticConversationContext.validReply(reply) else {
            record(.invalidReply)
            return
        }
        do {
            try replay.verifyIdentity()
        } catch {
            record(.replayInvalidated)
            return
        }
        guard DispatchTime.now() < request.deadline else {
            expireActiveRequest()
            record(.lateResultDiscarded)
            return
        }
        let submission = fakeSend(approvedSender, reply, request.deadline)
        if case .submitted = submission {
            guard DispatchTime.now() < request.deadline else {
                expireActiveRequest()
                record(.deliveryUncertain)
                return
            }
            history.append(SyntheticConversationExchange(user: request.prompt, assistant: reply))
            history = SyntheticConversationContext.suffix(history, fitting: "")
        }
        recordSubmission(submission, success: .askSimulated)
    }

    private func submit(_ reply: String, success: Event) {
        recordSubmission(fakeSend(approvedSender, reply, nil), success: success)
    }

    private func recordSubmission(_ submission: Submission, success: Event) {
        switch submission {
        case .submitted: record(success)
        case .failed: record(.deliveryFailed)
        case .unknown: record(.deliveryUncertain)
        }
    }
}

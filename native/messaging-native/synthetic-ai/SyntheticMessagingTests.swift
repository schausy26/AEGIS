import Darwin
import Foundation

private let fixtureSender = "+16125550123"
private let ask = "AEGIS ASK "

private struct SimulatedReply: Equatable {
    let recipient: String
    let body: String

    init(_ recipient: String, _ body: String) {
        self.recipient = recipient
        self.body = body
    }
}

private final class Capture {
    typealias Event = SyntheticMessagingRoute.Event

    private let lock = NSLock()
    private let eventArrived = DispatchSemaphore(value: 0)
    private var audit: [Event] = []
    private var sends: [SimulatedReply] = []
    private var calls = 0

    var events: [Event] { lock.withLock { audit } }
    var replies: [SimulatedReply] { lock.withLock { sends } }
    var mockCalls: Int { lock.withLock { calls } }

    func record(_ event: Event) {
        lock.withLock { audit.append(event) }
        eventArrived.signal()
    }

    func send(_ recipient: String, _ body: String, _ deadline: DispatchTime? = nil) -> SyntheticMessagingRoute.Submission {
        lock.withLock { sends.append(SimulatedReply(recipient, body)) }
        return .submitted
    }

    func noteMockCall() {
        lock.withLock { calls += 1 }
    }

    func wait(for event: Event, count: Int = 1) {
        let deadline = DispatchTime.now() + .seconds(5)
        while events.filter({ $0 == event }).count < count {
            precondition(eventArrived.wait(timeout: deadline) == .success, "Missing fixture event \(event.rawValue)")
        }
    }
}

@main
private struct SyntheticMessagingTests {
    static func main() throws {
        try disabledByDefault()
        try authorizationAndInput()
        try oneReplyAndDurableReplay()
        try boundedWorkerAndDeadline()
        try failedInferenceAndOutputValidation()
        try ledgerFailure()
        try recallAndIsolation()
        try resetDuringRequest()
        try deliveryCommit()
        boundsAndBudgets()
        print("All 10 synthetic AI messaging suites passed.")
    }

    private static func candidate(
        _ guid: String?, _ body: String?, sender: String? = fixtureSender,
        service: String = "iMessage", fromMe: Int = 0, chatCount: Int = 1,
        participantCount: Int = 1, chat: String = fixtureSender, participantMatches: Bool = true
    ) -> MessageCandidate {
        MessageCandidate(guid: guid, sender: sender, service: service, fromMe: fromMe,
                         chatCount: chatCount, participantCount: participantCount,
                         chatIdentifier: chat, participantMatches: participantMatches, body: body)
    }

    private static func disabledByDefault() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let route = SyntheticMessagingRoute(
                approvedSender: fixtureSender, replay: try ProtectedState(folder: folder.path),
                respond: { _, _, _ in preconditionFailure("Disabled mock was invoked") },
                fakeSend: capture.send, record: capture.record
            )
            route.receive(candidate("disabled", ask + "sample"))
            precondition(capture.events == [.askDisabled] && capture.replies.isEmpty)
            route.receive(candidate("ping", "AEGIS PING"))
            precondition(capture.replies == [SimulatedReply(fixtureSender, "AEGIS ONLINE")])
        }
        print("PASS: ASK disabled by default and exact PING remains available")
    }

    private static func authorizationAndInput() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let route = SyntheticMessagingRoute(
                approvedSender: fixtureSender, replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { _, _, _ in preconditionFailure("Rejected input reached the mock") },
                fakeSend: capture.send, record: capture.record
            )
            let request = ask + "sample"
            for message in [
                candidate(nil, request),
                candidate("bad\u{0}guid", request),
                candidate("missing-sender", request, sender: nil),
                candidate("wrong-sender", request, sender: "+16125550124"),
                candidate("sms", request, service: "SMS"),
                candidate("outgoing", request, fromMe: 1),
                candidate("multiple-chats", request, chatCount: 2),
                candidate("group", request, participantCount: 2),
                candidate("wrong-chat", request, chat: "+16125550124"),
                candidate("missing-participant", request, participantMatches: false),
            ] {
                route.receive(message)
                precondition(capture.events.last == .unauthorized)
            }
            let malformed = ["", "   ", "line\nbreak", "line\u{2028}separator", "NUL\u{0}", "<|role|>",
                             String(repeating: "é", count: 513)]
            for (index, text) in malformed.enumerated() {
                route.receive(candidate("malformed-\(index)", ask + text))
                precondition(capture.events.last == .malformed)
            }
            route.receive(candidate("missing-body", nil))
            precondition(capture.events.last == .malformed)
            for (index, text) in ["a normal message", "aegis ask question", "AEGIS ASK"].enumerated() {
                route.receive(candidate("ignored-\(index)", text))
                precondition(capture.events.last == .ignored)
            }
            precondition(capture.replies.isEmpty)
        }
        print("PASS: sender, direction, service, and one-to-one restrictions plus malformed input")
    }

    private static func oneReplyAndDurableReplay() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let message = candidate("once", ask + String(repeating: "é", count: 274))
            do {
                let route = SyntheticMessagingRoute(
                    approvedSender: fixtureSender, replay: try ProtectedState(folder: folder.path),
                    askEnabled: true, fakeSend: capture.send, record: capture.record
                )
                DispatchQueue.concurrentPerform(iterations: 12) { _ in route.receive(message) }
                capture.wait(for: .askSimulated)
                // Drain completion on the routing queue before reopening the lock.
                route.receive(message)
                precondition(capture.events.filter { $0 == .askScheduled }.count == 1)
                precondition(capture.events.filter { $0 == .duplicate }.count == 12)
                precondition(capture.replies == [SimulatedReply(fixtureSender, "Synthetic reply.")])
            }
            let reopened = SyntheticMessagingRoute(
                approvedSender: fixtureSender, replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { _, _, _ in preconditionFailure("Durable duplicate reached the mock") },
                fakeSend: capture.send, record: capture.record
            )
            reopened.receive(message)
            reopened.receive(candidate("once", "AEGIS PING"))
            precondition(capture.events.suffix(2).elementsEqual([.duplicate, .duplicate]))
            precondition(capture.replies.count == 1)
        }
        print("PASS: exact synthetic input budget, one reply under concurrent duplicates, and durable replay")
    }

    private static func boundedWorkerAndDeadline() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let route = SyntheticMessagingRoute(
                approvedSender: fixtureSender, replay: try ProtectedState(folder: folder.path), askEnabled: true,
                timeoutMilliseconds: 1_000,
                respond: { prompt, _, _ in
                    capture.noteMockCall()
                    if prompt == "stalled" {
                        started.signal()
                        precondition(release.wait(timeout: .now() + .seconds(5)) == .success, "Fixture gate timed out")
                    }
                    return "Synthetic reply."
                },
                fakeSend: capture.send, record: capture.record
            )
            let stale = candidate("stale", ask + "expired before intake")
            route.receive(stale, receivedAt: .now() - .seconds(3))
            precondition(capture.events.last == .askExpired && capture.mockCalls == 0)
            let slow = candidate("slow", ask + "stalled")
            route.receive(slow)
            precondition(started.wait(timeout: .now() + .seconds(4)) == .success)
            route.receive(candidate("ping-while-pending", "AEGIS PING"))
            precondition(capture.replies.count == 1 && capture.replies[0].body == "AEGIS ONLINE")
            route.receive(slow)
            precondition(capture.events.last == .duplicate)
            let pendingBusy = candidate("pending-busy", ask + "arrived during active worker")
            route.receive(pendingBusy)
            precondition(capture.events.filter { $0 == .askBusy }.count == 1)
            capture.wait(for: .askExpired, count: 2)
            let busy = candidate("busy", ask + "arrived during expired worker")
            route.receive(busy)
            precondition(capture.events.filter { $0 == .askBusy }.count == 2 && capture.mockCalls == 1)
            route.receive(candidate("ping-while-expired", "AEGIS PING"))
            precondition(capture.replies.count == 2 && capture.replies.allSatisfy { $0.body == "AEGIS ONLINE" })

            release.signal()
            capture.wait(for: .lateResultDiscarded)
            precondition(capture.events.filter { $0 == .askExpired }.count == 2 && capture.replies.count == 2)
            for replay in [stale, slow, pendingBusy, busy] {
                route.receive(replay)
                precondition(capture.events.last == .duplicate)
            }
            route.receive(candidate("after-drain", ask + "new request"))
            capture.wait(for: .askSimulated)
            precondition(capture.mockCalls == 2 && capture.replies.count == 3)
        }
        print("PASS: expired inputs, pending and expired worker slot, responsive PING, and late result suppression")
    }

    private static func failedInferenceAndOutputValidation() throws {
        enum MockError: Error { case refused(String) }
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let sentinel = "PRIVATE_FIXTURE_SENTINEL"
            let outputLimit = String(repeating: "é", count: SyntheticConversationContext.replyBytes / 2)
            let route = SyntheticMessagingRoute(
                approvedSender: fixtureSender, replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { prompt, _, _ in
                    capture.noteMockCall()
                    switch prompt {
                    case sentinel: throw MockError.refused(sentinel)
                    case "oversized": return outputLimit + "!"
                    case "invalid": return "value\u{2029}" + sentinel
                    case "blank": return "  "
                    default: return outputLimit
                    }
                },
                fakeSend: capture.send, record: capture.record
            )
            let failure = candidate("mock-failure", ask + sentinel)
            route.receive(failure)
            capture.wait(for: .mockFailed)
            route.receive(failure)
            precondition(capture.events.last == .duplicate)
            for (index, key) in ["oversized", "invalid", "blank"].enumerated() {
                let message = candidate("invalid-output-\(index)", ask + key)
                route.receive(message)
                capture.wait(for: .invalidReply, count: index + 1)
                route.receive(message)
                precondition(capture.events.last == .duplicate)
            }
            precondition(capture.replies.isEmpty && capture.mockCalls == 4)
            route.receive(candidate("valid-output", ask + "at boundary"))
            capture.wait(for: .askSimulated)
            precondition(capture.replies == [SimulatedReply(fixtureSender, outputLimit)])
            let diagnostics = capture.events.map(\.rawValue).joined(separator: "\n")
            precondition(!diagnostics.contains(sentinel) && !diagnostics.contains(fixtureSender))
        }
        print("PASS: failed mock and invalid output make zero attempts, with category-only diagnostics")
    }

    private static func ledgerFailure() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let route = SyntheticMessagingRoute(
                approvedSender: fixtureSender, replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { prompt, _, _ in
                    precondition(prompt == "admitted before a change")
                    started.signal()
                    precondition(release.wait(timeout: .now() + .seconds(4)) == .success, "Fixture gate timed out")
                    return "Synthetic reply."
                },
                fakeSend: capture.send, record: capture.record
            )
            let ledger = folder.appendingPathComponent("replay.sqlite3").path
            precondition(chmod(ledger, 0o644) == 0)
            route.receive(candidate("unadmitted", ask + "needs replay admission"))
            route.receive(candidate("unadmitted-ping", "AEGIS PING"))
            precondition(capture.events == [.admissionFailed, .admissionFailed] && capture.replies.isEmpty)
            precondition(chmod(ledger, 0o600) == 0)
            route.receive(candidate("changed-after-admit", ask + "admitted before a change"))
            precondition(started.wait(timeout: .now() + .seconds(4)) == .success)
            precondition(chmod(ledger, 0o644) == 0)
            release.signal()
            capture.wait(for: .replayInvalidated)
            precondition(capture.replies.isEmpty)
        }
        print("PASS: unsafe replay state prevents sends at admission and after mock completion")
    }

    private static func recallAndIsolation() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let route = SyntheticMessagingRoute(approvedSender: fixtureSender,
                replay: try ProtectedState(folder: folder.path), askEnabled: true,
                fakeSend: capture.send, record: capture.record)
            route.receive(candidate("recall-1", ask + SyntheticMessagingRoute.rememberPrefix + "cobalt"))
            capture.wait(for: .askSimulated)
            route.receive(candidate("other-chat", ask + SyntheticMessagingRoute.recallPrompt, chat: "+16125550124"))
            route.receive(candidate("other-sender", ask + SyntheticMessagingRoute.rememberPrefix + "violet",
                                    sender: "+16125550124"))
            precondition(capture.events.suffix(2).elementsEqual([.unauthorized, .unauthorized]))
            route.receive(candidate("recall-2", ask + SyntheticMessagingRoute.recallPrompt))
            capture.wait(for: .askSimulated, count: 2)
            precondition(capture.replies.map(\.body) == ["Synthetic reply.", "cobalt"])

            // A separate listener context has no copy of another route's history.
            try SyntheticReplayFixture.withLedger { other in
                let isolated = Capture()
                let newcomer = SyntheticMessagingRoute(approvedSender: fixtureSender,
                    replay: try ProtectedState(folder: other.path), askEnabled: true,
                    fakeSend: isolated.send, record: isolated.record)
                newcomer.receive(candidate("new-listener", ask + SyntheticMessagingRoute.recallPrompt))
                isolated.wait(for: .askSimulated)
                precondition(isolated.replies.map(\.body) == ["No fixture phrase."])
            }
        }
        print("PASS: sequential recall, authorized conversation isolation, and empty new listener context")
    }

    private static func resetDuringRequest() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let pendingPrompt = SyntheticMessagingRoute.rememberPrefix + "pending"
            let route = SyntheticMessagingRoute(approvedSender: fixtureSender,
                replay: try ProtectedState(folder: folder.path), askEnabled: true,
                respond: { prompt, history, _ in
                    if prompt == pendingPrompt {
                        started.signal()
                        precondition(release.wait(timeout: .now() + .seconds(3)) == .success)
                    }
                    return SyntheticMessagingRoute.mockReply(prompt, history: history)
                }, fakeSend: capture.send, record: capture.record)
            route.receive(candidate("reset-seed", ask + SyntheticMessagingRoute.rememberPrefix + "original"))
            capture.wait(for: .askSimulated)
            route.receive(candidate("reset-pending", ask + pendingPrompt))
            precondition(started.wait(timeout: .now() + .seconds(3)) == .success)
            route.receive(candidate("wrong-reset", "AEGIS ASK RESET", chat: "+16125550124"))
            precondition(capture.events.last == .unauthorized)
            let reset = candidate("reset", "AEGIS ASK RESET")
            route.receive(reset)
            precondition(capture.events.last == .contextReset)
            route.receive(reset)
            precondition(capture.events.last == .duplicate)
            route.receive(candidate("reset-busy", ask + SyntheticMessagingRoute.recallPrompt))
            precondition(capture.events.last == .askBusy)
            route.receive(candidate("reset-ping", MessagePolicy.command))
            release.signal()
            capture.wait(for: .contextInvalidated)
            route.receive(candidate("reset-read", ask + SyntheticMessagingRoute.recallPrompt))
            capture.wait(for: .askSimulated, count: 2)
            precondition(capture.replies.map(\.body) == ["Synthetic reply.", MessagePolicy.reply, "No fixture phrase."])
        }
        print("PASS: authorized replay-protected reset suppresses a stale completion without blocking PING")
    }

    private static func deliveryCommit() throws {
        try SyntheticReplayFixture.withLedger { folder in
            let capture = Capture()
            let failed = SyntheticMessagingRoute.rememberPrefix + "failed"
            let uncertain = SyntheticMessagingRoute.rememberPrefix + "uncertain"
            let late = SyntheticMessagingRoute.rememberPrefix + "late"
            let route = SyntheticMessagingRoute(approvedSender: fixtureSender,
                replay: try ProtectedState(folder: folder.path), askEnabled: true,
                timeoutMilliseconds: 250,
                respond: { prompt, history, _ in
                    if [failed, uncertain, late].contains(prompt) { return prompt }
                    return SyntheticMessagingRoute.mockReply(prompt, history: history)
                }, fakeSend: { recipient, body, _ in
                    _ = capture.send(recipient, body)
                    if body == failed { return .failed }
                    if body == uncertain { return .unknown }
                    if body == late { Thread.sleep(forTimeInterval: 0.35) }
                    return .submitted
                }, record: capture.record)
            for (id, prompt, result) in [("delivery-1", failed, Capture.Event.deliveryFailed),
                                         ("delivery-2", uncertain, .deliveryUncertain),
                                         ("delivery-3", late, .deliveryUncertain)] {
                let message = candidate(id, ask + prompt)
                route.receive(message)
                capture.wait(for: result, count: prompt == late ? 2 : 1)
                route.receive(message)
                precondition(capture.events.last == .duplicate)
            }
            precondition(!capture.events.contains(.askSimulated))
            route.receive(candidate("delivery-4", ask + SyntheticMessagingRoute.recallPrompt))
            capture.wait(for: .askSimulated)
            precondition(capture.replies.map(\.body) == [failed, uncertain, late, "No fixture phrase."])
        }
        print("PASS: failed, uncertain and late delivery each attempt once with no exchange commit or retry")
    }

    private static func boundsAndBudgets() {
        typealias Context = SyntheticConversationContext
        let pairs = (1...5).map { SyntheticConversationExchange(user: "u\($0)", assistant: "a\($0)") }
        precondition(Context.suffix(pairs, fitting: "") == Array(pairs.dropFirst()))
        let heavy = SyntheticConversationExchange(user: String(repeating: "é", count: 100), assistant: "ok")
        precondition(Context.suffix([heavy, pairs[0]], fitting: String(repeating: "x", count: 300)) == [pairs[0]])
        precondition(Context.fits([], prompt: String(repeating: "é", count: 274)))
        precondition(!Context.fits([], prompt: String(repeating: "é", count: 275)))
        precondition(!Context.validReply(String(repeating: "😀", count: 25)))
        precondition(!Context.validText("reserved <|start|>") && !Context.validText("line\nfeed"))

        let start = DispatchTime(uptimeNanoseconds: 100_000_000_000)
        let budget = SyntheticInferenceBudget(callerDeadline: start + .seconds(45))
        precondition(budget.startupDeadline(from: start + .seconds(3)) == start + .seconds(28))
        precondition(budget.generationDeadline(from: start + .seconds(28)) == start + .seconds(33))
        precondition(budget.generationDeadline(from: start + .seconds(37)) == start + .seconds(33))
        precondition(budget.cleanupDeadline == start + .seconds(41))
        precondition(budget.backendDeadline == start + .seconds(43))
        print("PASS: complete exchange eviction, UTF-8 limits, reserved markers and monotonic deadline reserves")
    }
}

import Foundation

@main struct PolicyTests {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func req(_ sender: String = "approved", _ auth: Bool = true, _ peer: Bool = true,
                 _ action: String = "press_fixture_button", _ target: String = "own_fixture",
                 _ nonce: String = String(repeating: "a", count: 32), _ age: TimeInterval = 0) -> SyntheticRequest {
            SyntheticRequest(sender: sender, authenticatedSender: auth, authenticatedPeer: peer,
                             action: action, target: target, nonce: nonce, issuedAt: now.addingTimeInterval(-age))
        }
        var gate = SyntheticGate(allowedSender: "approved")
        precondition(gate.decide(req("untrusted"), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req("approved", false), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req("approved", true, false), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req("approved", true, true, "shell"), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req("approved", true, true, "press_fixture_button", "other_app"), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req("approved", true, true, "press_fixture_button", "own_fixture", "bad"), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req("approved", true, true, "press_fixture_button", "own_fixture", String(repeating: "b", count: 32), 61), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req(), confirmed: false, now: now) == .needsConfirmation)
        precondition(gate.decide(req(), confirmed: true, now: now) == .approved)
        precondition(gate.decide(req(), confirmed: true, now: now) == .rejected)
        precondition(gate.decide(req("approved", true, true, "press_fixture_button", "own_fixture", String(repeating: "c", count: 32), -1), confirmed: true, now: now) == .rejected)
        var bounded = SyntheticGate(allowedSender: "approved")
        for value in 0..<512 {
            let nonce = String(format: "%032x", value)
            precondition(bounded.decide(req("approved", true, true, "press_fixture_button", "own_fixture", nonce), confirmed: true, now: now) == .approved)
        }
        precondition(bounded.decide(req("approved", true, true, "press_fixture_button", "own_fixture", String(format: "%032x", 512)), confirmed: true, now: now) == .rejected)
        print("Synthetic sender, confirmation, scope, and replay policy checks passed")
    }
}

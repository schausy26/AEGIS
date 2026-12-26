import Foundation

/// A synthetic, non-persistent policy experiment. This type is not connected
/// to Messages, IPC, the model, or any system action.
enum SyntheticDecision: Equatable { case rejected, needsConfirmation, approved }
struct SyntheticRequest {
    let sender: String
    let authenticatedSender: Bool
    let authenticatedPeer: Bool
    let action: String
    let target: String
    let nonce: String
    let issuedAt: Date
}

struct SyntheticGate {
    private let allowedSender: String
    private var used = Set<String>()
    init(allowedSender: String) { self.allowedSender = allowedSender }

    mutating func decide(_ request: SyntheticRequest, confirmed: Bool, now: Date) -> SyntheticDecision {
        guard request.authenticatedSender, request.authenticatedPeer,
              !allowedSender.isEmpty, request.sender == allowedSender,
              request.action == "press_fixture_button", request.target == "own_fixture",
              request.nonce.utf8.count == 32,
              request.nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              now.timeIntervalSince(request.issuedAt) >= 0,
              now.timeIntervalSince(request.issuedAt) <= 60,
              used.count < 512, !used.contains(request.nonce) else { return .rejected }
        guard confirmed else { return .needsConfirmation }
        used.insert(request.nonce)
        return .approved
    }
}

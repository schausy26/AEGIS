import Foundation
import CoreFoundation

/// This prototype is intentionally limited to one AEGIS-owned fixture window.
/// No model-controlled paths, PIDs, URLs, coordinates, shell commands or text entry.
enum FixtureAction: String, Codable, Equatable {
    case pressFixtureButton = "press_fixture_button"
    case finish = "finish"
}

enum PolicyError: Error, Equatable {
    case invalidDecision
    case invalidSequence
    case actionLimit
    case verificationFailed
}

struct Decision: Equatable {
    let action: FixtureAction
    static func decode(_ input: Data) throws -> Decision {
        guard input.count <= 2048,
              let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              Set(object.keys) == Set(["version", "action"]),
              let version = object["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1.0,
              let actionString = object["action"] as? String,
              let action = FixtureAction(rawValue: actionString)
        else { throw PolicyError.invalidDecision }
        return Decision(action: action)
    }
}

/// Authorization and state transitions are native decisions, not model output.
struct RunPolicy {
    private(set) var actions = 0
    private(set) var verified = false
    let maxActions = 1

    mutating func completeIfVerified(observedCompleted: Bool) throws {
        guard actions == 1, observedCompleted, !verified else { throw PolicyError.verificationFailed }
        verified = true
    }

    mutating func accept(_ action: FixtureAction, observedCompleted: Bool) throws -> Bool {
        switch action {
        case .pressFixtureButton:
            guard !observedCompleted, !verified else { throw PolicyError.invalidSequence }
            guard actions < maxActions else { throw PolicyError.actionLimit }
            actions += 1
            return true
        case .finish:
            try completeIfVerified(observedCompleted: observedCompleted)
            return false
        }
    }
}

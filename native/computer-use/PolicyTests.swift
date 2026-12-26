import Foundation
import CoreFoundation

@main struct PolicyTests {
    static func main() throws {
        func assertReject(_ s: String) {
            precondition((try? Decision.decode(Data(s.utf8))) == nil, "unexpectedly accepted: \(s)")
        }
        let press = try Decision.decode(Data(#"{"version":1,"action":"press_fixture_button"}"#.utf8))
        precondition(press.action == .pressFixtureButton)
        let finish = try Decision.decode(Data(#"{"version":1,"action":"finish"}"#.utf8))
        precondition(finish.action == .finish)
        for s in ["", "{}", "[]", #"{"version":true,"action":"finish"}"#,
                  #"{"version":2,"action":"finish"}"#,
                  #"{"version":1,"action":"click","x":50,"y":50}"#,
                  #"{"version":1,"action":"press_fixture_button","path":"/tmp/x"}"#,
                  #"{"version":1,"action":"shell"}"#, #"{"version":1,"action":"delete"}"#,
                  #"{"version":1,"action":"press_fixture_button","target":"other.app"}"#] { assertReject(s) }
        var p = RunPolicy()
        do { _ = try p.accept(.finish, observedCompleted: true); preconditionFailure("finish before action") } catch PolicyError.verificationFailed {}
        let shouldPress = try p.accept(.pressFixtureButton, observedCompleted: false)
        precondition(shouldPress)
        do { _ = try p.accept(.pressFixtureButton, observedCompleted: false); preconditionFailure("duplicate action") } catch PolicyError.actionLimit {}
        do { _ = try p.accept(.finish, observedCompleted: false); preconditionFailure("missing verification") } catch PolicyError.verificationFailed {}
        do { try p.completeIfVerified(observedCompleted: false); preconditionFailure("false verification accepted") } catch PolicyError.verificationFailed {}
        try p.completeIfVerified(observedCompleted: true)
        precondition(p.verified)
        do { _ = try p.accept(.pressFixtureButton, observedCompleted: false); preconditionFailure("action after completion") } catch PolicyError.invalidSequence {}
        do { try p.completeIfVerified(observedCompleted: true); preconditionFailure("completion repeated") } catch PolicyError.verificationFailed {}
        var neverActed = RunPolicy()
        do { try neverActed.completeIfVerified(observedCompleted: true); preconditionFailure("completion before action") } catch PolicyError.verificationFailed {}
        print("Policy tests passed")
    }
}

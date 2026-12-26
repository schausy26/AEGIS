import Foundation

// Phase 4.0B candidate responder, integrated with the Phase 5 service core.
// The listener accepts only the read-only snapshot provider; the snapshot
// feature stays default off and the kill switch always wins. The kill-switch
// path is rechecked for every message, so creating the switch file disables
// further lookups without a restart. No model, hybrid pipeline or enrollment
// path is compiled into this decision. A non-Crimson ASK message receives a
// bounded refusal instead of an inference call.
struct PilotCrimson: AssistantProvider {
    static let disabledReply = "CRIMSON snapshot: disabled"
    static let notCrimsonReply = "sim CRIMSON: AI disabled"
    static let malformedReply = "CRIMSON snapshot: invalid request"

    let capability: ServiceCapabilityID = .crimsonSnapshot
    private let configuration: ServiceRuntimeConfiguration
    private let responder: CrimsonResponder?
    private let killSwitch: String
    private let probe: (String) -> Bool?

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         policy: CrimsonSnapshotPolicy = CrimsonSnapshotPolicy(),
         killSwitch: String = CrimsonSnapshotFeature.killSwitchPath,
         probe: @escaping (String) -> Bool? = CrimsonSnapshotFeature.killSwitchPresent) {
        let configuration = ServiceRuntimeConfiguration(environment: environment)
        self.configuration = configuration
        self.killSwitch = killSwitch
        self.probe = probe
        let descriptor = ServiceCapabilities.descriptor(for: .crimsonSnapshot)
        // The provider object exists only when the default-off flag is set.
        // Admission and reply still check the live capability health, so the
        // kill switch always wins.
        if configuration.requests(descriptor) {
            responder = CrimsonResponder(source: .snapshot(policy))
        } else {
            responder = nil
        }
    }

    /// Live health derived from the shared service core. A kill switch created
    /// after startup changes this value immediately without a restart.
    var health: ServiceCapabilityHealth {
        ServiceHealth.capability(.crimsonSnapshot, configuration: configuration,
                                 killSwitchPath: killSwitch, probe: probe)
    }

    var admitsNaturalLanguage: Bool {
        health.state == .enabled
    }

    /// Natural-language admission is gated on live capability health and the
    /// deterministic Crimson gate.
    func admits(_ prompt: String) -> Bool {
        health.state == .enabled && CrimsonNaturalLanguage.mayBeCrimson(prompt)
    }

    func respond(_ prompt: String, history: [SyntheticConversationExchange],
                 budget: SyntheticInferenceBudget) throws -> String {
        guard let responder, health.state == .enabled else { return Self.disabledReply }
        switch responder.route(prompt, history: history, budget: budget) {
        case .notCrimson:
            return Self.notCrimsonReply
        case .malformed:
            return Self.malformedReply
        case .reply(let reply):
            return reply
        }
    }
}

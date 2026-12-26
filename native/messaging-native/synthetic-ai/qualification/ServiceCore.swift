import Foundation

// Phase 5 shared service abstractions. The existing iMessage route,
// authorization, replay ledger and single-flight behavior stay unchanged. A
// capability descriptor owns its runtime flag, kill-switch path, provider and
// health state. Routing selects a registered provider without letting one
// capability enable another.

enum ServiceCapabilityID: String, CaseIterable {
    case crimsonSnapshot = "crimson.snapshot"
    case localInference = "local.inference"
}

struct ServiceCapabilityDescriptor: Equatable {
    let id: ServiceCapabilityID
    let name: String
    let summary: String
    let readOnly: Bool
    let implemented: Bool
    let authorization: String
    let enableVariable: String
    let killSwitchPath: String
}

enum ServiceCapabilities {
    static let all: [ServiceCapabilityDescriptor] = [
        ServiceCapabilityDescriptor(
            id: .crimsonSnapshot,
            name: "Crimson Hour snapshot",
            summary: "Read one checked snapshot and answer bounded Crimson requests.",
            readOnly: true,
            implemented: true,
            authorization: "Authorized iMessage sender",
            enableVariable: CrimsonSnapshotFeature.enableVariable,
            killSwitchPath: CrimsonSnapshotFeature.killSwitchPath),
        ServiceCapabilityDescriptor(
            id: .localInference,
            name: "Local inference",
            summary: "Planned local model provider. Not available in the conversation listener.",
            readOnly: true,
            implemented: false,
            authorization: "Separately approved local runner",
            enableVariable: "AEGIS_LOCAL_INFERENCE",
            killSwitchPath: "/Users/AEGISaegis/Library/AEGIS Ping Runtime/local-inference.disabled"),
    ]

    static func descriptor(for id: ServiceCapabilityID) -> ServiceCapabilityDescriptor {
        guard let match = all.first(where: { $0.id == id }) else {
            preconditionFailure("missing capability descriptor")
        }
        return match
    }
}

struct ServiceRuntimeConfiguration: Equatable {
    let environment: [String: String]

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    /// Only the exact value "1" requests the capability. Everything else stays
    /// disabled by default.
    func requests(_ descriptor: ServiceCapabilityDescriptor) -> Bool {
        environment[descriptor.enableVariable] == "1"
    }
}

enum ServiceCapabilityState: String, Equatable {
    case disabledByDefault = "disabled_by_default"
    case notApproved = "not_approved"
    case killSwitchActive = "kill_switch_active"
    case killSwitchUnavailable = "kill_switch_unavailable"
    case unimplemented
    case enabled
}

struct ServiceCapabilityHealth: Equatable {
    let id: ServiceCapabilityID
    let state: ServiceCapabilityState
    let readOnly: Bool
    let authorization: String
}

enum ServiceHealth {
    /// Resolve one capability independently. A probe failure fails closed.
    /// `approved` is the reviewed capability allowlist for this build. When it
    /// is supplied, an environment flag alone cannot enable a capability that
    /// the build did not approve. `nil` keeps the existing Phase 5 behavior.
    static func capability(
        _ id: ServiceCapabilityID,
        configuration: ServiceRuntimeConfiguration,
        killSwitchPath: String? = nil,
        approved: Set<ServiceCapabilityID>? = nil,
        probe: (String) -> Bool? = CrimsonSnapshotFeature.killSwitchPresent
    ) -> ServiceCapabilityHealth {
        let descriptor = ServiceCapabilities.descriptor(for: id)
        let path = killSwitchPath ?? descriptor.killSwitchPath
        let state: ServiceCapabilityState
        if !descriptor.implemented {
            state = .unimplemented
        } else if !configuration.requests(descriptor) {
            state = .disabledByDefault
        } else if let approved, !approved.contains(id) {
            state = .notApproved
        } else if let present = probe(path) {
            state = present ? .killSwitchActive : .enabled
        } else {
            state = .killSwitchUnavailable
        }
        return ServiceCapabilityHealth(id: id, state: state,
            readOnly: descriptor.readOnly, authorization: descriptor.authorization)
    }

    static func all(
        configuration: ServiceRuntimeConfiguration,
        approved: Set<ServiceCapabilityID>? = nil,
        probe: (String) -> Bool? = CrimsonSnapshotFeature.killSwitchPresent
    ) -> [ServiceCapabilityHealth] {
        ServiceCapabilityID.allCases.map {
            capability($0, configuration: configuration, approved: approved, probe: probe)
        }
    }

    /// Fixed, bounded capability summary. Names and states are allowlisted.
    static func summary(_ health: ServiceCapabilityHealth) -> String {
        "\(health.id.rawValue)=\(health.state.rawValue)"
    }
}

// MARK: Structured logging

enum ServiceLogEvent: String {
    case startup = "startup"
    case serviceHealth = "service_health"
    case lifecycle = "lifecycle"
    case shutdown = "shutdown"
    case recovery = "recovery"
    case management = "management"
}

enum ServiceLogger {
    static let maxValueBytes = 64

    /// Allow only short bounded labels. Request text, paths, raw errors and
    /// control characters cannot pass this filter.
    static func safeToken(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= maxValueBytes else { return nil }
        let allowed = value.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return (value >= 48 && value <= 57) || (value >= 65 && value <= 90) ||
                (value >= 97 && value <= 122) || value == 46 || value == 95 || value == 45
        }
        return allowed ? value : nil
    }

    /// Render one line with fixed fields only. Any invalid label drops the
    /// whole record rather than logging untrusted text.
    static func line(event: ServiceLogEvent, fields: [(String, String)]) -> String? {
        guard let name = safeToken(event.rawValue) else { return nil }
        var parts = ["phase5", "stage=service", "event=\(name)"]
        for (key, value) in fields {
            guard let safeKey = safeToken(key), let safeValue = safeToken(value) else {
                return nil
            }
            parts.append("\(safeKey)=\(safeValue)")
        }
        return parts.joined(separator: " ")
    }

    static func emit(event: ServiceLogEvent, fields: [(String, String)],
                     sink: (String) -> Void = { line in
                         print(line)
                         fflush(stdout)
                     }) {
        guard let record = line(event: event, fields: fields) else { return }
        sink(record)
    }
}

// MARK: Provider and routing abstractions

protocol AssistantProvider {
    var capability: ServiceCapabilityID { get }
    func admits(_ prompt: String) -> Bool
    func respond(_ prompt: String, history: [SyntheticConversationExchange],
                 budget: SyntheticInferenceBudget) throws -> String
}

struct ServiceRouter {
    let providers: [AssistantProvider]

    func admits(_ prompt: String) -> Bool {
        providers.contains { $0.admits(prompt) }
    }

    func provider(for prompt: String) -> AssistantProvider? {
        providers.first { $0.admits(prompt) }
    }

    /// Pick the first provider that admits the prompt. Structured commands are
    /// still delivered to the first registered provider so existing refusal and
    /// disabled wording stays unchanged.
    func respond(_ prompt: String, history: [SyntheticConversationExchange],
                 budget: SyntheticInferenceBudget) throws -> String? {
        guard let provider = provider(for: prompt) ?? providers.first else { return nil }
        return try provider.respond(prompt, history: history, budget: budget)
    }
}

enum MessagingTransportOutcome: Equatable {
    case submitted, failed, unknown
}

/// Thin transport seam for the iMessage reply adapter. Authorization and replay
/// stay in SyntheticMessagingRoute; this seam only checks protected input and
/// submits a bounded reply.
protocol MessagingTransportAdapter {
    func verifyInput() -> Bool
    func submit(recipient: String, body: String, deadline: DispatchTime?) -> MessagingTransportOutcome
}

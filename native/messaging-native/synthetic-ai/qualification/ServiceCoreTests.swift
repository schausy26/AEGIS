import Foundation

// Offline checks for the Phase 5 service core. No listener, message, portal,
// credential, permission or live delivery is used.
enum ServiceCoreTests {
    private enum Failure: Error { case failed(String) }

    private static func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw Failure.failed(name) }
        print("PASS: \(name)")
    }

    private struct StubProvider: AssistantProvider {
        let capability: ServiceCapabilityID
        let matched: Bool
        let reply: String
        func admits(_ prompt: String) -> Bool { matched }
        func respond(_ prompt: String, history: [SyntheticConversationExchange],
                     budget: SyntheticInferenceBudget) throws -> String { reply }
    }

    static func run() throws {
        let crimson = ServiceCapabilities.descriptor(for: .crimsonSnapshot)
        let inference = ServiceCapabilities.descriptor(for: .localInference)
        try check(crimson.id == .crimsonSnapshot && crimson.readOnly &&
                  crimson.authorization == "Authorized iMessage sender",
                  "crimson capability is read-only with explicit authorization")
        try check(crimson.enableVariable == CrimsonSnapshotFeature.enableVariable &&
                  crimson.killSwitchPath == CrimsonSnapshotFeature.killSwitchPath,
                  "crimson capability keeps the Phase 4 enable variable and kill switch")
        try check(crimson.killSwitchPath != inference.killSwitchPath &&
                  crimson.enableVariable != inference.enableVariable,
                  "capabilities have independent flags and kill switches")
        try check(!ServiceRuntimeConfiguration(environment: [:]).requests(crimson),
                  "service capability is disabled by default")
        try check(ServiceRuntimeConfiguration(environment: ["AEGIS_CRIMSON_SNAPSHOT": "true"])
                    .requests(crimson) == false,
                  "service flag accepts only the exact value 1")

        let off = ServiceRuntimeConfiguration(environment: [:])
        try check(ServiceHealth.capability(.crimsonSnapshot, configuration: off,
                                           probe: { _ in false }).state == .disabledByDefault,
                  "disabled feature health is disabled_by_default")
        let on = ServiceRuntimeConfiguration(environment: ["AEGIS_CRIMSON_SNAPSHOT": "1"])
        try check(ServiceHealth.capability(.crimsonSnapshot, configuration: on,
                                           probe: { _ in false }).state == .enabled,
                  "enabled feature with clear kill switch is enabled")
        try check(ServiceHealth.capability(.crimsonSnapshot, configuration: on,
                                           probe: { _ in true }).state == .killSwitchActive,
                  "active kill switch is reported")
        try check(ServiceHealth.capability(.crimsonSnapshot, configuration: on,
                                           probe: { _ in nil }).state == .killSwitchUnavailable,
                  "unreadable kill switch fails closed in health")
        // Only the crimson path is present; the local capability stays disabled.
        let independent = ServiceRuntimeConfiguration(environment: [
            "AEGIS_CRIMSON_SNAPSHOT": "1", "AEGIS_LOCAL_INFERENCE": "1",
        ])
        let health = ServiceHealth.all(configuration: independent,
            probe: { path in path == crimson.killSwitchPath })
        try check(health.first(where: { $0.id == .crimsonSnapshot })?.state == .killSwitchActive &&
                  health.first(where: { $0.id == .localInference })?.state == .unimplemented,
                  "one capability kill switch does not enable an unimplemented capability")
        try check(ServiceHealth.capability(.localInference, configuration: independent,
                                           probe: { _ in false }).state == .unimplemented,
                  "unimplemented capability never reports enabled")
        try check(ServiceHealth.summary(health[0]) == "crimson.snapshot=kill_switch_active",
                  "health summary uses fixed bounded labels")

        guard let line = ServiceLogger.line(event: .serviceHealth,
            fields: [("capability", "crimson.snapshot"), ("state", "enabled")]) else {
            try check(false, "structured log line renders")
            return
        }
        try check(line == "phase5 stage=service event=service_health capability=crimson.snapshot state=enabled",
                  "structured log uses fixed fields")
        try check(ServiceLogger.line(event: .serviceHealth,
            fields: [("prompt", "hello world")]) == nil,
                  "structured log rejects request text and spaces")
        try check(ServiceLogger.line(event: .serviceHealth,
            fields: [("path", "/Users/Shared/secret")]) == nil,
                  "structured log rejects paths")
        try check(ServiceLogger.line(event: .serviceHealth,
            fields: [("value", String(repeating: "a", count: 65))]) == nil,
                  "structured log rejects oversized values")

        let first = StubProvider(capability: .localInference, matched: false, reply: "first")
        let second = StubProvider(capability: .crimsonSnapshot, matched: true, reply: "second")
        let router = ServiceRouter(providers: [first, second])
        let budget = SyntheticInferenceBudget(callerDeadline: DispatchTime.now() + .seconds(5))
        try check(router.admits("anything") && router.provider(for: "anything")?.capability == .crimsonSnapshot,
                  "router selects the admitting provider")
        try check(try router.respond("anything", history: [], budget: budget) == "second",
                  "router uses the selected provider reply")
        let fallback = ServiceRouter(providers: [first])
        try check(try fallback.respond("anything", history: [], budget: budget) == "first",
                  "router keeps the first provider for structured refusal wording")
        try check(ServiceRouter(providers: []).admits("anything") == false &&
                  (try ServiceRouter(providers: []).respond("anything", history: [], budget: budget)) == nil,
                  "empty router fails closed")

        let pilot = PilotCrimson(environment: [:], policy: CrimsonSnapshotPolicy(path: "/none"),
                                 killSwitch: "/none", probe: { _ in false })
        try check(pilot.health.state == .disabledByDefault && !pilot.admitsNaturalLanguage,
                  "PilotCrimson reports disabled health")
        let enabledPilot = PilotCrimson(environment: ["AEGIS_CRIMSON_SNAPSHOT": "1"],
            policy: CrimsonSnapshotPolicy(path: "/none"), killSwitch: "/none", probe: { _ in false })
        try check(enabledPilot.health.state == .enabled && enabledPilot.admits("Who has crimson hour today?"),
                  "PilotCrimson reports enabled health and admits natural language")
        var killed = false
        let dynamic = PilotCrimson(environment: ["AEGIS_CRIMSON_SNAPSHOT": "1"],
            policy: CrimsonSnapshotPolicy(path: "/none"), killSwitch: "/dynamic-health",
            probe: { _ in killed })
        try check(dynamic.health.state == .enabled, "dynamic kill switch starts absent")
        killed = true
        try check(dynamic.health.state == .killSwitchActive &&
                  !dynamic.admits("Who has crimson hour today?") &&
                  !dynamic.admitsNaturalLanguage,
                  "dynamic kill switch updates live health without restart")
        try ServiceLifecycleTests.run()
    }
}

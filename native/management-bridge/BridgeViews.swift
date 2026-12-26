import Combine
import Foundation
import SwiftUI

final class AgentViewModel: ObservableObject {
    @Published var snapshot: AgentSnapshot
    let failureMessage: String?
    let isPreview: Bool
    private var timer: Timer?

    init(server: BridgeAgentServer?, failureMessage: String? = nil, previewSnapshot: AgentSnapshot? = nil) {
        self.failureMessage = failureMessage
        self.isPreview = previewSnapshot != nil
        if let previewSnapshot {
            self.snapshot = previewSnapshot
            return
        }
        if let server {
            self.snapshot = server.snapshot()
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.snapshot = server.snapshot()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            self.snapshot = AgentSnapshot(
                running: false,
                listening: false,
                accountUID: BridgeAccountPolicy.agent.uid,
                accountName: BridgeAccountPolicy.agent.accountName,
                pin: "",
                uptimeSeconds: 0,
                authenticatedConnections: 0,
                completedRequests: 0,
                rejectedConnections: 0,
                replayRefusals: 0,
                malformedRequests: 0,
                lastCategory: nil,
                lastRequestAt: nil,
                admissionCount: nil,
                stateHealthy: false
            )
        }
    }

    deinit {
        timer?.invalidate()
    }
}

struct ManagerRootView: View {
    @ObservedObject var model: ManagerViewModel

    var body: some View {
        ManagerContentView(
            snapshot: model.snapshot,
            navigation: model.navigation,
            onRefresh: { model.refresh() },
            onDiagnostic: { model.runDiagnostic($0) },
            onService: { action, service in model.attemptService(action, service: service) }
        )
    }
}

struct ManagerContentView: View {
    let snapshot: ManagerSnapshot
    let onRefresh: () -> Void
    let onDiagnostic: (BridgeOperation) -> Void
    let onService: (ServiceAction, ApprovedService) -> Void
    @ObservedObject var navigation: ManagerPageState

    init(
        snapshot: ManagerSnapshot,
        navigation: ManagerPageState,
        onRefresh: @escaping () -> Void,
        onDiagnostic: @escaping (BridgeOperation) -> Void,
        onService: @escaping (ServiceAction, ApprovedService) -> Void
    ) {
        self.snapshot = snapshot
        self.onRefresh = onRefresh
        self.onDiagnostic = onDiagnostic
        self.onService = onService
        self._navigation = ObservedObject(wrappedValue: navigation)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                header
                ScrollView {
                    pageContent
                        .padding(22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                footer
            }
            .background(BridgeTheme.background)
        }
        .background(BridgeTheme.background)
        .foregroundColor(BridgeTheme.text)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundColor(BridgeTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("AEGIS")
                        .font(.system(size: 23, weight: .bold))
                        .tracking(3.0)
                        .foregroundColor(BridgeTheme.accentSoft)
                    Text("MANAGEMENT BRIDGE")
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .tracking(1.2)
                        .foregroundColor(BridgeTheme.muted)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 30)

            Text("WORKSTATION / BRIDGE")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(1.1)
                .foregroundColor(BridgeTheme.muted)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)

            VStack(spacing: 6) {
                ForEach(ManagerPage.allCases) { item in
                    Button {
                        navigation.page = item
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 18)
                            Text(item.title)
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                        }
                        .foregroundColor(navigation.page == item ? BridgeTheme.accentSoft : BridgeTheme.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .background(navigation.page == item ? BridgeTheme.accent.opacity(0.14) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(navigation.page == item ? BridgeTheme.borderStrong : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                }
            }

            Spacer(minLength: 20)

            VStack(alignment: .leading, spacing: 10) {
                Text("LOCAL UNIX IPC")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(1.0)
                    .foregroundColor(BridgeTheme.accentSoft)
                Text("UID 501 -> UID 502")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(BridgeTheme.secondary)
                Text("No external network\ncontrol interface.")
                    .font(.system(size: 10))
                    .foregroundColor(BridgeTheme.muted)
                Divider().overlay(BridgeTheme.border)
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundColor(BridgeTheme.warning)
                    Text("LIVE CONTROLS LOCKED")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(BridgeTheme.warning)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BridgeTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(BridgeTheme.border, lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 18)
        }
        .frame(width: 222, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BridgeTheme.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(BridgeTheme.border).frame(width: 1)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AEGIS / CROSS-ACCOUNT OPERATIONS")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundColor(BridgeTheme.muted)
                Text(navigation.page.title)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(BridgeTheme.text)
            }
            Spacer()
            if snapshot.isPreview {
                StatusPill(text: "DESIGN PREVIEW", color: BridgeTheme.accent)
            }
            if let error = snapshot.lastError, snapshot.phase != .connected {
                Text(error.title.uppercased())
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(BridgeTheme.color(for: error))
            }
            StatusPill(text: snapshot.phase.label, color: BridgeTheme.color(for: snapshot.phase))
            BridgeActionButton(title: "Refresh", icon: "arrow.clockwise", action: onRefresh)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 17)
        .background(BridgeTheme.background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(BridgeTheme.border).frame(height: 1)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text("AEGIS MANAGEMENT BRIDGE · VERSION 2.7")
            Spacer()
            Text("LAST ATTEMPT \(timeString(snapshot.lastAttemptAt))")
            Text("HEARTBEAT \(String(format: "%.1f", Double(snapshot.heartbeatIntervalMs) / 1000.0))s")
            Text("LIVE CONTROLS LOCKED")
        }
        .font(.system(size: 9, design: .monospaced))
        .foregroundColor(BridgeTheme.muted)
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(BridgeTheme.panelDeep)
        .overlay(alignment: .top) {
            Rectangle().fill(BridgeTheme.border).frame(height: 1)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch navigation.page {
        case .overview:
            overviewPage
        case .diagnostics:
            diagnosticsPage
        case .services:
            servicesPage
        case .activity:
            activityPage
        }
    }

    // MARK: Overview

    private var overviewPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            if snapshot.isPreview {
                NoticeBox(
                    title: "Design preview with sample data",
                    message: "This window is a static preview. It is not a live bridge session.",
                    color: BridgeTheme.accent,
                    icon: "eye.fill"
                )
            }
            if snapshot.phase == .unavailable {
                NoticeBox(
                    title: snapshot.lastError?.title ?? "Agent unavailable",
                    message: snapshot.lastError?.explanation
                        ?? BridgeCategory.unavailable.explanation,
                    color: BridgeTheme.danger
                )
            } else if snapshot.phase == .stale {
                NoticeBox(
                    title: "Stale heartbeat",
                    message: snapshot.lastError?.explanation
                        ?? "The last successful heartbeat is outside the freshness limit. Values below may be old.",
                    color: BridgeTheme.warning
                )
            }
            if let statusError = snapshot.statusError, snapshot.phase == .connected {
                NoticeBox(
                    title: "Status refresh failed: \(statusError.title)",
                    message: statusError.explanation,
                    color: BridgeTheme.warning
                )
            }

            introBanner

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                      spacing: 12) {
                MetricCard(
                    title: "Connection",
                    value: snapshot.phase.label,
                    detail: snapshot.lastSuccessAt == nil ? "No heartbeat yet" : "Last success \(timeString(snapshot.lastSuccessAt))",
                    color: BridgeTheme.color(for: snapshot.phase),
                    icon: "bolt.horizontal.circle"
                )
                MetricCard(
                    title: "Bridge uptime",
                    value: uptimeText(snapshot.statusFields["uptime_s"]),
                    detail: snapshot.statusFields["agent_account"].map { "\($0) · UID \(snapshot.statusFields["agent_uid"] ?? "—")" } ?? "Unavailable",
                    color: BridgeTheme.accentSoft,
                    icon: "clock"
                )
                MetricCard(
                    title: "Last communication",
                    value: snapshot.lastSuccessAt == nil ? "Never" : timeString(snapshot.lastSuccessAt),
                    detail: ageDetail(for: snapshot),
                    color: snapshot.phase == .connected ? BridgeTheme.success : BridgeTheme.warning,
                    icon: "arrow.left.arrow.right"
                )
                MetricCard(
                    title: "Readiness",
                    value: readinessHeadline,
                    detail: snapshot.readinessFields["level"] == nil ? "Run readiness check" : "6 bridge checks",
                    color: readinessColor,
                    icon: "checklist"
                )
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) {
                    liveDiagnosticsPanel
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                VStack(spacing: 16) {
                    readinessPanel
                    preparedControlsPanel
                    recentActivityPanel
                }
                .frame(width: 345, alignment: .topLeading)
            }
        }
    }

    private var introBanner: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("PHASE 2.7 / NATIVE BRIDGE")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundColor(BridgeTheme.accentSoft)
                Text("Cross-account management, verified at both ends.")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundColor(BridgeTheme.text)
                Text("Kernel UID checks and exact code-signature pins protect every connection. Live service controls stay locked until separate approval.")
                    .font(.system(size: 11))
                    .foregroundColor(BridgeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            Text("LOCAL ONLY")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(0.6)
                .foregroundColor(BridgeTheme.accentSoft)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(BridgeTheme.panelRaised)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(BridgeTheme.borderStrong, lineWidth: 1))
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color(hex: 0x1A283B), Color(hex: 0x151C26)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(BridgeTheme.borderStrong, lineWidth: 1))
    }

    private var liveDiagnosticsPanel: some View {
        PanelBox("Live diagnostics", eyebrow: "AGENT SNAPSHOT", trailing: snapshot.phase.label) {
            VStack(spacing: 0) {
                FactRow(
                    label: "Connection status",
                    value: snapshot.phase.label,
                    color: BridgeTheme.color(for: snapshot.phase),
                    detail: connectionDetail
                )
                FactRow(
                    label: "Last successful communication",
                    value: snapshot.lastSuccessAt == nil ? "Unavailable" : timeString(snapshot.lastSuccessAt),
                    color: snapshot.phase == .connected ? BridgeTheme.text : BridgeTheme.warning,
                    detail: snapshot.lastSuccessAt == nil ? "No authenticated heartbeat has succeeded." : ageDetail(for: snapshot)
                )
                FactRow(
                    label: "Heartbeat",
                    value: "Every \(String(format: "%.1f", Double(snapshot.heartbeatIntervalMs) / 1000.0)) s · stale after \(String(format: "%.1f", Double(snapshot.staleAfterMs) / 1000.0)) s",
                    color: snapshot.phase == .connected ? BridgeTheme.text : BridgeTheme.warning,
                    detail: snapshot.phase == .connected ? "Fresh authenticated heartbeat." : "Heartbeat freshness is not current."
                )
                FactRow(
                    label: "Bridge uptime",
                    value: uptimeText(snapshot.statusFields["uptime_s"]),
                    color: BridgeTheme.text,
                    detail: snapshot.statusFields["agent_account"] == nil ? "Unavailable until the agent answers." : "Reported by the authenticated UID 502 agent."
                )
                FactRow(
                    label: "Account identity",
                    value: accountIdentityText,
                    color: snapshot.statusFields["identity"] == "verified" ? BridgeTheme.success : BridgeTheme.warning,
                    detail: snapshot.statusFields["identity"] == nil ? "Unavailable" : "Kernel UID + pinned code signature. Presence is never used."
                )
                FactRow(
                    label: "Application presence",
                    value: "Freebuff: \(presenceName("presence_freebuff"))   ·   Fixed Ping: \(presenceName("presence_fixed_ping"))   ·   Pilot: \(presenceName("presence_conversation_pilot"))",
                    color: BridgeTheme.text,
                    detail: "Presence only. This indicator never authorizes an operation."
                )
                FactRow(
                    label: "Verified listener health",
                    value: "Bridge: \(listenerName(snapshot.statusFields["listener_bridge"]))   ·   Fixed Ping: \(listenerName(snapshot.statusFields["listener_fixed_ping"]))   ·   Pilot: Unavailable",
                    color: BridgeTheme.text,
                    detail: "Fixed Ping reports the shared lock only. It does not prove Messages access. Conversation Pilot has no verified probe."
                )
                FactRow(
                    label: "Diagnostic error category",
                    value: snapshot.lastError?.title ?? "None",
                    color: snapshot.lastError.map { BridgeTheme.color(for: $0) } ?? BridgeTheme.success,
                    detail: snapshot.lastError?.explanation ?? "No connection error is active."
                )
            }
        }
    }

    private var readinessPanel: some View {
        PanelBox("Readiness", eyebrow: "BRIDGE CHECKS", trailing: readinessHeadline) {
            VStack(spacing: 0) {
                readinessRow("Account identity", key: "check_identity")
                readinessRow("Code signature", key: "check_signature")
                readinessRow("State directory", key: "check_state")
                readinessRow("Replay ledger", key: "check_replay")
                readinessRow("Bridge listener", key: "check_listener")
                readinessRow("Service plane", key: "check_service_plane")
            }
            HStack {
                Text("Live controls: locked · Startup: not registered")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(BridgeTheme.muted)
                Spacer()
                BridgeActionButton(
                    title: "Check",
                    icon: "checkmark.circle",
                    disabled: snapshot.phase == .unavailable,
                    action: { onDiagnostic(.checkReadiness) }
                )
            }
            .padding(.top, 4)
        }
    }

    private var preparedControlsPanel: some View {
        PanelBox("Prepared controls", eyebrow: "APPROVAL GATES") {
            VStack(spacing: 0) {
                FactRow(label: "Live service controls", value: "Locked", color: BridgeTheme.warning,
                        detail: "Typed start, stop and restart operations exist and are tested against disposable mock services only.")
                FactRow(label: "Login startup", value: "Prepared, not registered", color: BridgeTheme.warning,
                        detail: "A bounded LaunchAgent plan is validated. No login item is written or enabled.")
                FactRow(label: "External network interface", value: "Not present", color: BridgeTheme.success,
                        detail: "Unix domain socket only. No TCP or remote control listener.")
            }
        }
    }

    private var recentActivityPanel: some View {
        PanelBox("Recent activity", eyebrow: "SESSION MEMORY", trailing: "\(snapshot.activity.count) EVENTS") {
            if snapshot.activity.isEmpty {
                Text("No activity yet. Connection and diagnostic events appear here.")
                    .font(.system(size: 11))
                    .foregroundColor(BridgeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(snapshot.activity.prefix(4))) { entry in
                        ActivityRow(entry: entry)
                    }
                }
            }
        }
    }

    // MARK: Diagnostics

    private var diagnosticsPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            if snapshot.phase == .unavailable {
                NoticeBox(
                    title: "Agent unavailable",
                    message: "The diagnostic controls are disabled until an authenticated heartbeat reaches the UID 502 agent. " + BridgeCategory.unavailable.explanation,
                    color: BridgeTheme.danger
                )
            }
            PanelBox("Approved diagnostic operations", eyebrow: "TYPED REQUESTS ONLY",
                     trailing: snapshot.phase == .unavailable ? "UNAVAILABLE" : "READY") {
                Text("Each request uses a fresh nonce, a short validity window, and a durable replay ledger. Results contain fixed categories and sanitized fields only.")
                    .font(.system(size: 11))
                    .foregroundColor(BridgeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(diagnosticOperations, id: \.rawValue) { operation in
                        DiagnosticCard(
                            operation: operation,
                            enabled: snapshot.phase != .unavailable,
                            action: { onDiagnostic(operation) }
                        )
                    }
                }
            }
            diagnosticResultPanel
        }
    }

    private var diagnosticOperations: [BridgeOperation] {
        [.verifyIdentity, .selfTest, .verifySignatures, .inspectListeners, .checkReadiness, .diagnosticSummary]
    }

    private var diagnosticResultPanel: some View {
        PanelBox("Sanitized result", eyebrow: "LAST OPERATION",
                 trailing: snapshot.diagnosticOutput?.result.category.title.uppercased() ?? "NO RESULT") {
            if let output = snapshot.diagnosticOutput {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Text(output.operation.title)
                            .font(.system(size: 14, weight: .semibold))
                        StatusPill(
                            text: output.result.ok ? "PASS" : "FAIL",
                            color: output.result.ok ? BridgeTheme.success : BridgeTheme.color(for: output.result.category)
                        )
                        Text("\(output.result.category.title) · \(output.result.elapsedMs) ms")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(BridgeTheme.secondary)
                        Spacer()
                    }
                    if !output.result.fields.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(output.result.fields.keys.sorted(), id: \.self) { key in
                                FactRow(
                                    label: friendlyFieldName(key),
                                    value: friendlyFieldValue(key: key, value: output.result.fields[key] ?? ""),
                                    color: fieldColor(key: key, value: output.result.fields[key] ?? ""),
                                    mono: key.contains("cdhash") || key.contains("uid")
                                )
                            }
                        }
                    } else {
                        Text(output.result.category.explanation)
                            .font(.system(size: 11))
                            .foregroundColor(BridgeTheme.secondary)
                    }
                }
            } else {
                Text("No diagnostic run yet. Choose an operation above. Results appear here and in Activity.")
                    .font(.system(size: 11))
                    .foregroundColor(BridgeTheme.secondary)
            }
        }
    }

    // MARK: Services

    private var servicesPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            NoticeBox(
                title: "Live service controls are locked",
                message: "Phase 2.7 implements typed start, stop and restart operations and tests them against disposable in-memory mock services. No live process is started, stopped, or restarted. Separate explicit approval is required before activation.",
                color: BridgeTheme.warning,
                icon: "lock.fill"
            )
            ForEach(ApprovedService.allCases, id: \.rawValue) { service in
                serviceCard(service)
            }
            startupPanel
        }
    }

    private func serviceCard(_ service: ApprovedService) -> some View {
        let listenerState = serviceListenerState(service)
        return PanelBox(service.displayName, eyebrow: "APPROVED SERVICE", trailing: listenerState.text.uppercased()) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(service.detail)
                            .font(.system(size: 11))
                            .foregroundColor(BridgeTheme.secondary)
                        Text(service.rawValue)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(BridgeTheme.muted)
                    }
                    Spacer()
                    StatusPill(text: listenerState.text.uppercased(), color: listenerState.color)
                }
                HStack(spacing: 9) {
                    ForEach(ServiceAction.allCases, id: \.rawValue) { action in
                        BridgeActionButton(
                            title: "\(action.title) \(service.displayName)",
                            icon: "lock.fill",
                            prominent: false,
                            disabled: true,
                            action: { onService(action, service) }
                        )
                    }
                    Spacer()
                    Text("Live controls disabled")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(BridgeTheme.warning)
                }
                Text(serviceStatusNote(service))
                    .font(.system(size: 10))
                    .foregroundColor(BridgeTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var startupPanel: some View {
        PanelBox("Login startup", eyebrow: "PREPARED OPT-IN", trailing: "NOT REGISTERED") {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "power")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(BridgeTheme.warning)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Prepared, not registered")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(BridgeTheme.warning)
                        Text("The next step can install an opt-in LaunchAgent for the UID 502 agent at login. This build writes no plist and calls no registration API.")
                            .font(.system(size: 11))
                            .foregroundColor(BridgeTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(spacing: 0) {
                    FactRow(label: "Label", value: LoginStartupPlan.label, mono: true)
                    FactRow(label: "Planned location", value: "~/Library/LaunchAgents/\(LoginStartupPlan.label).plist", mono: true)
                    FactRow(label: "Session type", value: "Aqua (logged-in UID 502 session)", color: BridgeTheme.text)
                    FactRow(label: "Registration", value: "Prepared, not registered", color: BridgeTheme.warning)
                }
            }
        }
    }

    // MARK: Activity

    private var activityPage: some View {
        PanelBox("Activity history", eyebrow: "SESSION MEMORY", trailing: "\(snapshot.activity.count) / \(BridgeManagerSession.maximumActivity)") {
            if snapshot.activity.isEmpty {
                Text("No activity yet. Connection transitions, diagnostic results, and any service-control attempts appear here. Activity is kept in memory only.")
                    .font(.system(size: 11))
                    .foregroundColor(BridgeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(snapshot.activity) { entry in
                        ActivityRow(entry: entry)
                    }
                }
            }
            Text("Activity entries contain fixed operation names and categories. They contain no paths, prompts, or raw errors.")
                .font(.system(size: 10))
                .foregroundColor(BridgeTheme.muted)
                .padding(.top, 4)
        }
    }

    // MARK: Helpers

    private var connectionDetail: String {
        if let error = snapshot.lastError, snapshot.phase != .connected {
            return error.explanation
        }
        switch snapshot.phase {
        case .connected: return "Authenticated heartbeat is fresh."
        case .connecting: return "Waiting for the first authenticated heartbeat."
        case .stale: return BridgeCategory.staleHeartbeat.explanation
        case .unavailable: return BridgeCategory.unavailable.explanation
        }
    }

    private var accountIdentityText: String {
        guard let agentUID = snapshot.statusFields["agent_uid"],
              let agentAccount = snapshot.statusFields["agent_account"],
              let managerUID = snapshot.statusFields["manager_uid"],
              let managerAccount = snapshot.statusFields["manager_account"] else {
            return "Unavailable"
        }
        return "\(managerAccount) (UID \(managerUID)) -> \(agentAccount) (UID \(agentUID))"
    }

    private var readinessHeadline: String {
        guard let level = snapshot.readinessFields["level"] ?? snapshot.statusFields["ready_level"] else {
            return snapshot.phase == .unavailable ? "UNAVAILABLE" : "UNKNOWN"
        }
        switch level {
        case "ready": return "READY"
        case "not_ready": return "NOT READY"
        default: return level.uppercased().replacingOccurrences(of: "_", with: " ")
        }
    }

    private var readinessColor: Color {
        switch readinessHeadline {
        case "READY": return BridgeTheme.success
        case "NOT READY": return BridgeTheme.danger
        default: return BridgeTheme.warning
        }
    }

    private func readinessRow(_ title: String, key: String) -> some View {
        let value = snapshot.readinessFields[key]
        let passed = value == "pass"
        let color: Color = value == nil ? BridgeTheme.muted : (passed ? BridgeTheme.success : BridgeTheme.danger)
        let text = value == nil ? "Unknown" : (passed ? "Pass" : "Fail")
        return HStack(spacing: 8) {
            Image(systemName: passed ? "checkmark.circle.fill" : (value == nil ? "questionmark.circle" : "xmark.circle.fill"))
                .font(.system(size: 11))
                .foregroundColor(color)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(BridgeTheme.text)
            Spacer()
            Text(text)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(color)
        }
        .padding(.vertical, 7)
    }

    private func presenceName(_ key: String) -> String {
        let raw = snapshot.statusFields[key] ?? "unavailable"
        switch raw {
        case "observed": return "Observed"
        case "not_observed": return "Not observed"
        default: return "Unavailable"
        }
    }

    private func listenerName(_ raw: String?) -> String {
        switch raw {
        case "lock_held": return "Lock held"
        case "not_detected": return "Not observed"
        case "verified": return "Verified"
        case "unavailable": return "Unavailable"
        default: return "Unavailable"
        }
    }

    private func serviceListenerState(_ service: ApprovedService) -> (text: String, color: Color) {
        switch service {
        case .fixedPing:
            switch snapshot.statusFields["listener_fixed_ping"] {
            case "lock_held": return ("Lock held", BridgeTheme.success)
            case "not_detected": return ("Not observed", BridgeTheme.muted)
            default: return ("Unavailable", BridgeTheme.warning)
            }
        case .conversationPilot:
            return ("Unavailable", BridgeTheme.warning)
        }
    }

    private func serviceStatusNote(_ service: ApprovedService) -> String {
        switch service {
        case .fixedPing:
            let raw = snapshot.statusFields["listener_fixed_ping"] ?? "unavailable"
            switch raw {
            case "lock_held":
                return "The shared listener lock is held under UID 502. This probe does not prove Messages access or reply readiness."
            case "not_detected":
                return "The shared listener lock is free. No Fixed Ping listener is observed."
            default:
                return "The listener lock path is absent or failed ownership and permission checks. No health claim is made."
            }
        case .conversationPilot:
            return "No verified live listener probe is defined for this research app. Status stays explicitly unavailable."
        }
    }

    private func ageDetail(for snapshot: ManagerSnapshot) -> String {
        guard let last = snapshot.lastSuccessAt else { return "Never" }
        let seconds = max(0, Int(Date().timeIntervalSince(last)))
        if snapshot.phase == .stale {
            return "Stale · last success \(seconds) s ago"
        }
        if snapshot.phase == .connected {
            return "\(seconds) s ago"
        }
        return "Last success \(seconds) s ago"
    }

    private func fieldColor(key: String, value: String) -> Color {
        if value == "fail" || value == "invalid" || value == "unverified" || value == "not_ready" {
            return BridgeTheme.danger
        }
        if value == "pass" || value == "verified" || value == "ok" || value == "ready" ||
            value.contains("verified") {
            return BridgeTheme.success
        }
        if value == "unavailable" || value == "not_installed" || value.contains("locked") ||
            value.contains("not_registered") || value.contains("mock") {
            return BridgeTheme.warning
        }
        return BridgeTheme.text
    }

    private func friendlyFieldName(_ key: String) -> String {
        switch key {
        case "self_cdhash": return "Self CDHash"
        case "fixed_ping_signature": return "Fixed Ping signature"
        case "self_signature": return "Self signature"
        case "listener_fixed_ping": return "Fixed Ping listener"
        case "listener_bridge": return "Bridge listener"
        case "listener_conversation_pilot": return "Conversation Pilot listener"
        case "presence": return "Application presence"
        case "presence_note": return "Presence scope"
        case "live_controls": return "Live controls"
        case "login_startup": return "Login startup"
        default:
            return key.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func friendlyFieldValue(key: String, value: String) -> String {
        switch value {
        case "pass": return "Pass"
        case "fail": return "Fail"
        case "verified": return "Verified"
        case "invalid": return "Invalid"
        case "unverified": return "Unverified"
        case "ready": return "Ready"
        case "not_ready": return "Not ready"
        case "unavailable": return "Unavailable"
        case "lock_held": return "Lock held"
        case "not_detected": return "Not detected"
        case "yes": return "Yes"
        case "no": return "No"
        case "verified_recorded": return "Verified (recorded pin)"
        case "verified_other_build": return "Valid signature, different build"
        case "not_installed": return "Not installed"
        case "prepared_not_registered": return "Prepared, not registered"
        case "presence_only_not_authorization": return "Presence only — never used for authorization"
        case "lock_probe_only_not_messages_health": return "Lock probe only — not Messages health"
        case "no_verified_probe": return "No verified probe"
        default:
            return value.replacingOccurrences(of: "_", with: " ")
        }
    }

    private func uptimeText(_ raw: String?) -> String {
        guard let raw, let seconds = Int(raw) else { return "Unavailable" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 { return "\(hours)h \(String(format: "%02d", minutes))m" }
        if minutes > 0 { return "\(minutes)m \(String(format: "%02d", secs))s" }
        return "\(secs)s"
    }

    private func timeString(_ date: Date?) -> String {
        guard let date else { return "NEVER" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

struct ActivityRow: View {
    let entry: ActivityEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(timeString(entry.timestamp))
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(BridgeTheme.muted)
                .frame(width: 56, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.operation)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(BridgeTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(entry.category.title) · \(entry.detail)")
                    .font(.system(size: 10))
                    .foregroundColor(BridgeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            StatusPill(
                text: entry.outcome,
                color: entry.outcome == "PASS" ? BridgeTheme.success :
                    (entry.category == .approvalRequired ? BridgeTheme.warning : BridgeTheme.danger)
            )
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            Rectangle().fill(BridgeTheme.border.opacity(0.6)).frame(height: 1)
        }
    }

    private func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

// MARK: Agent view

struct AgentRootView: View {
    @ObservedObject var model: AgentViewModel

    var body: some View {
        ZStack {
            BridgeTheme.background
            VStack(alignment: .leading, spacing: 17) {
                agentHeader
                if let failure = model.failureMessage {
                    NoticeBox(
                        title: "Agent not running",
                        message: failure + " No listener is exposed. Fix the cause, then quit and relaunch the signed app in the approved AEGISaegis account.",
                        color: BridgeTheme.danger
                    )
                }
                if model.isPreview {
                    NoticeBox(
                        title: "Design preview with sample data",
                        message: "This window is a static preview. It is not a live bridge session.",
                        color: BridgeTheme.accent,
                        icon: "eye.fill"
                    )
                }
                agentMetrics
                agentFacts
                Spacer(minLength: 0)
                agentFooter
            }
            .padding(24)
        }
        .frame(minWidth: 760, minHeight: 590)
        .foregroundColor(BridgeTheme.text)
    }

    private var agentHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(BridgeTheme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("AEGIS MANAGEMENT BRIDGE")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundColor(BridgeTheme.muted)
                Text("Bridge Agent · UID 502")
                    .font(.system(size: 23, weight: .semibold))
            }
            Spacer()
            if model.isPreview {
                StatusPill(text: "DESIGN PREVIEW", color: BridgeTheme.accent)
            }
            StatusPill(
                text: model.snapshot.listening ? "LISTENING" : "NOT RUNNING",
                color: model.snapshot.listening ? BridgeTheme.success : BridgeTheme.danger
            )
        }
    }

    private var agentMetrics: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            MetricCard(
                title: "Authenticated",
                value: String(model.snapshot.authenticatedConnections),
                detail: "Verified peer connections",
                color: BridgeTheme.accentSoft,
                icon: "checkmark.shield"
            )
            MetricCard(
                title: "Requests",
                value: String(model.snapshot.completedRequests),
                detail: "Typed requests answered",
                color: BridgeTheme.success,
                icon: "arrow.left.arrow.right"
            )
            MetricCard(
                title: "Rejected",
                value: String(model.snapshot.rejectedConnections),
                detail: "Authentication failures",
                color: model.snapshot.rejectedConnections > 0 ? BridgeTheme.warning : BridgeTheme.muted,
                icon: "xmark.shield"
            )
            MetricCard(
                title: "Replay refusals",
                value: String(model.snapshot.replayRefusals),
                detail: "Duplicate requests blocked",
                color: model.snapshot.replayRefusals > 0 ? BridgeTheme.warning : BridgeTheme.muted,
                icon: "arrow.uturn.backward.circle"
            )
        }
    }

    private var agentFacts: some View {
        PanelBox("Agent identity and policy", eyebrow: "LOCAL STATE", trailing: "SELF-PINNED BUILD") {
            VStack(spacing: 0) {
                FactRow(
                    label: "Account identity",
                    value: "\(model.snapshot.accountName) (UID \(model.snapshot.accountUID))",
                    color: BridgeTheme.success,
                    detail: "Real and effective UID plus account name must match AEGISaegis."
                )
                FactRow(
                    label: "Code signature pin",
                    value: model.snapshot.pin.isEmpty ? "Unavailable" : model.snapshot.pin,
                    color: BridgeTheme.accentSoft,
                    mono: true,
                    detail: "The peer must have this executable's exact CDHash and UID 501."
                )
                FactRow(
                    label: "Uptime",
                    value: uptimeText,
                    color: BridgeTheme.text
                )
                FactRow(
                    label: "Replay ledger",
                    value: model.snapshot.stateHealthy ? "Healthy" : "Unavailable",
                    color: model.snapshot.stateHealthy ? BridgeTheme.success : BridgeTheme.danger,
                    detail: model.snapshot.admissionCount.map { "\($0) retained admission records" } ?? "No ledger count available."
                )
                FactRow(
                    label: "Last request",
                    value: model.snapshot.lastCategory?.title ?? "None",
                    color: model.snapshot.lastCategory.map { BridgeTheme.color(for: $0) } ?? BridgeTheme.muted,
                    detail: model.snapshot.lastRequestAt.map { "Last seen at \(timeString($0))." } ?? "No request has arrived."
                )
                FactRow(
                    label: "Live service controls",
                    value: "Locked",
                    color: BridgeTheme.warning,
                    detail: "Start, stop and restart return approval_required. No live process is controlled."
                )
                FactRow(
                    label: "Login startup",
                    value: "Prepared, not registered",
                    color: BridgeTheme.warning,
                    detail: "No LaunchAgent is written or loaded by this build."
                )
            }
        }
    }

    private var agentFooter: some View {
        HStack {
            Text("Close this window to keep the agent running. Quit from the app menu to stop.")
                .font(.system(size: 10))
                .foregroundColor(BridgeTheme.muted)
            Spacer()
            Text("NO EXTERNAL NETWORK")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(BridgeTheme.accentSoft)
        }
    }

    private var uptimeText: String {
        let seconds = model.snapshot.uptimeSeconds
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 { return "\(hours)h \(String(format: "%02d", minutes))m" }
        if minutes > 0 { return "\(minutes)m \(String(format: "%02d", secs))s" }
        return "\(secs)s"
    }

    private func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

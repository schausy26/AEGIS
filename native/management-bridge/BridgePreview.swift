import AppKit
import Foundation
import SwiftUI

enum BridgePreviewError: Error {
    case renderFailed
    case encodingFailed
}

enum BridgePreviewData {
    static func managerSnapshot() -> ManagerSnapshot {
        let now = Date()
        var snapshot = ManagerSnapshot()
        snapshot.isPreview = true
        snapshot.phase = .connected
        snapshot.lastSuccessAt = now.addingTimeInterval(-1)
        snapshot.lastAttemptAt = now.addingTimeInterval(-1)
        snapshot.heartbeatIntervalMs = 2_000
        snapshot.staleAfterMs = 6_000
        snapshot.statusFields = [
            "agent_uid": "502",
            "agent_account": "AEGISaegis",
            "manager_uid": "501",
            "manager_account": "exampleuser",
            "identity": "verified",
            "peer_signature": "verified",
            "local_signature": "verified",
            "uptime_s": "3672",
            "presence_freebuff": "observed",
            "presence_fixed_ping": "not_observed",
            "presence_conversation_pilot": "unavailable",
            "presence_note": "presence_only_not_authorization",
            "listener_bridge": "verified",
            "listener_fixed_ping": "not_detected",
            "listener_conversation_pilot": "unavailable",
            "service_fixed_ping": "not_observed",
            "service_conversation_pilot": "unavailable",
            "live_service_controls": "disabled",
            "login_startup": "prepared_not_registered",
            "replay_ledger": "ok",
            "ready_level": "ready"
        ]
        snapshot.readinessFields = [
            "level": "ready",
            "check_identity": "pass",
            "check_signature": "pass",
            "check_state": "pass",
            "check_replay": "pass",
            "check_listener": "pass",
            "check_service_plane": "pass",
            "live_controls": "disabled",
            "login_startup": "prepared_not_registered",
            "listener_fixed_ping": "not_detected",
            "service_conversation_pilot": "unavailable"
        ]
        snapshot.diagnosticOutput = DiagnosticOutput(
            operation: .checkReadiness,
            result: BridgeCallResult(
                ok: true,
                category: .ok,
                fields: snapshot.readinessFields,
                elapsedMs: 14,
                requestID: "00000000-0000-0000-0000-000000000000"
            ),
            timestamp: now.addingTimeInterval(-4)
        )
        snapshot.activity = [
            ActivityEntry(
                timestamp: now.addingTimeInterval(-1),
                operation: "Heartbeat",
                outcome: "PASS",
                category: .ok,
                detail: "Authenticated agent ready."
            ),
            ActivityEntry(
                timestamp: now.addingTimeInterval(-4),
                operation: "Check readiness",
                outcome: "PASS",
                category: .ok,
                detail: "6 of 6 bridge checks passed."
            ),
            ActivityEntry(
                timestamp: now.addingTimeInterval(-18),
                operation: "Inspect listeners",
                outcome: "PASS",
                category: .ok,
                detail: "Bridge verified. Fixed Ping lock probe complete."
            ),
            ActivityEntry(
                timestamp: now.addingTimeInterval(-42),
                operation: "Verify signatures",
                outcome: "PASS",
                category: .ok,
                detail: "Self signature verified. Fixed Ping unavailable."
            ),
            ActivityEntry(
                timestamp: now.addingTimeInterval(-75),
                operation: "Start Fixed Ping Listener",
                outcome: "BLOCKED",
                category: .approvalRequired,
                detail: "Live service controls are not enabled."
            ),
            ActivityEntry(
                timestamp: now.addingTimeInterval(-110),
                operation: "Connection",
                outcome: "PASS",
                category: .ok,
                detail: "Authenticated heartbeat established."
            )
        ]
        return snapshot
    }

    static func agentSnapshot() -> AgentSnapshot {
        AgentSnapshot(
            running: true,
            listening: true,
            accountUID: 502,
            accountName: "AEGISaegis",
            pin: "4c9a0f5d7e2b8136a1c4d9e8f0b2a6c35d7e9f11",
            uptimeSeconds: 3672,
            authenticatedConnections: 42,
            completedRequests: 128,
            rejectedConnections: 1,
            replayRefusals: 0,
            malformedRequests: 0,
            lastCategory: .ok,
            lastRequestAt: Date().addingTimeInterval(-1),
            admissionCount: 128,
            stateHealthy: true
        )
    }
}

enum BridgePreview {
    static func renderAll(toDirectory directory: String) throws {
        try MainActor.assumeIsolated {
            try renderAllOnMain(toDirectory: directory)
        }
    }

    @MainActor
    private static func renderAllOnMain(toDirectory directory: String) throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(
            atPath: directory,
            withIntermediateDirectories: true,
            attributes: nil
        )
        let snapshot = BridgePreviewData.managerSnapshot()
        let managerPages: [(String, ManagerPage)] = [
            ("manager-overview", .overview),
            ("manager-diagnostics", .diagnostics),
            ("manager-services", .services),
            ("manager-activity", .activity)
        ]
        for (name, page) in managerPages {
            let navigation = ManagerPageState(page)
            let view = ManagerContentView(
                snapshot: snapshot,
                navigation: navigation,
                onRefresh: {},
                onDiagnostic: { _ in },
                onService: { _, _ in }
            )
            try render(
                view: view,
                size: CGSize(width: 1180, height: 840),
                to: directory + "/" + name + ".png"
            )
        }
        let agentView = AgentRootView(model: AgentViewModel(
            server: nil,
            previewSnapshot: BridgePreviewData.agentSnapshot()
        ))
        try render(
            view: agentView,
            size: CGSize(width: 820, height: 760),
            to: directory + "/agent.png"
        )
    }

    @MainActor
    private static func render<V: View>(view: V, size: CGSize, to path: String) throws {
        let frame = NSRect(origin: .zero, size: size)
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.frame = frame
        let window = NSWindow(
            contentRect: NSRect(x: -12_000, y: -12_000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(red: 0.05, green: 0.067, blue: 0.094, alpha: 1.0)
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw BridgePreviewError.renderFailed
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else {
            throw BridgePreviewError.encodingFailed
        }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

import AppKit
import Foundation
import SwiftUI

enum BridgeAppMain {
    static func run() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst())

        if arguments.first == "--render-preview" {
            guard arguments.count == 2 else {
                fputs("Usage: AEGIS Management Bridge --render-preview <directory>\n", stderr)
                exit(2)
            }
            do {
                try BridgePreview.renderAll(toDirectory: arguments[1])
                print("PREVIEW_RENDERED \(arguments[1])")
                exit(0)
            } catch {
                fputs("PREVIEW_FAILED \(error)\n", stderr)
                exit(1)
            }
        }

        if arguments == ["--print-startup-plan"] {
            do {
                let plan = try LoginStartup.planForAgent(executablePath: executablePath())
                let data = try plan.plistData()
                guard let xml = String(data: data, encoding: .utf8) else {
                    throw LoginStartupError.encodingFailed
                }
                print(xml, terminator: "")
                exit(0)
            } catch {
                fputs("STARTUP_PLAN_FAILED \(error)\n", stderr)
                exit(1)
            }
        }

        let allowed: Set<String> = ["--agent", "--manager", "--ui-smoke"]
        guard arguments.allSatisfy({ allowed.contains($0) }) else {
            fputs("Unsupported arguments. Valid options: --agent, --manager, --ui-smoke, --print-startup-plan, --render-preview <directory>.\n", stderr)
            exit(2)
        }
        if arguments.contains("--agent") && arguments.contains("--manager") {
            fputs("Choose only one role: --agent or --manager.\n", stderr)
            exit(2)
        }
        let requestedRole: BridgeRole?
        if arguments.contains("--agent") {
            requestedRole = .agent
        } else if arguments.contains("--manager") {
            requestedRole = .manager
        } else {
            requestedRole = nil
        }
        let smoke = arguments.contains("--ui-smoke")

        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let delegate = BridgeAppDelegate(requestedRole: requestedRole, smoke: smoke)
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
        exit(0)
    }

    static func executablePath() -> String {
        if let url = Bundle.main.executableURL {
            return url.resolvingSymlinksInPath().path
        }
        return CommandLine.arguments[0]
    }
}

private struct BridgeFailureView: View {
    let title: String
    let message: String

    var body: some View {
        ZStack {
            BridgeTheme.background
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 12) {
                    Image(systemName: "shield.slash")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(BridgeTheme.danger)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AEGIS MANAGEMENT BRIDGE")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .tracking(1.2)
                            .foregroundColor(BridgeTheme.muted)
                        Text(title)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundColor(BridgeTheme.text)
                    }
                }
                NoticeBox(title: "Startup refused", message: message, color: BridgeTheme.danger)
                Text("The bridge fails closed. No socket, service control, or diagnostic operation is active.")
                    .font(.system(size: 11))
                    .foregroundColor(BridgeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text("NO BRIDGE LISTENER ACTIVE · LOCAL ONLY")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(BridgeTheme.muted)
            }
            .padding(26)
        }
        .frame(minWidth: 540, minHeight: 300)
        .foregroundColor(BridgeTheme.text)
    }
}

final class BridgeAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let requestedRole: BridgeRole?
    private let smoke: Bool

    private var window: NSWindow?
    private var managerSession: BridgeManagerSession?
    private var managerViewModel: ManagerViewModel?
    private var agentServer: BridgeAgentServer?
    private var agentViewModel: AgentViewModel?
    private var smokeTimer: Timer?
    private var terminateOnLastWindowClose = true
    private var cleanedUp = false

    init(requestedRole: BridgeRole?, smoke: Bool) {
        self.requestedRole = requestedRole
        self.smoke = smoke
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()

        guard let current = BridgeAccountPolicy.current() else {
            failStartup("Operating-system identity could not be verified.")
            return
        }
        let role: BridgeRole
        if let requestedRole {
            let expected = BridgeAccountPolicy.expectedIdentity(for: requestedRole)
            guard current == expected else {
                let suffix = smoke ? " SMOKE_FAILED" : ""
                failStartup("\(requestedRole.title) role requires \(expected.accountName) (UID \(expected.uid)). This process runs as \(current.accountName) (UID \(current.uid)).\(suffix)")
                return
            }
            role = requestedRole
        } else if current == BridgeAccountPolicy.manager {
            role = .manager
        } else if current == BridgeAccountPolicy.agent {
            role = .agent
        } else {
            failStartup("Run this app in exampleuser (UID 501) or AEGISaegis (UID 502). This account is not approved.")
            return
        }

        let pin: String
        do {
            pin = try CodeSignatureIdentity.ownCDHash()
            try CodeSignatureIdentity.verifySelf(expectedHash: pin)
        } catch {
            failStartup("The app signature did not pass self-verification. Startup refused.")
            return
        }

        switch role {
        case .manager:
            startManager(pin: pin)
        case .agent:
            startAgent(pin: pin)
        }
    }

    private func startManager(pin: String) {
        do {
            let configuration = BridgeConfiguration.productionManager(pin: pin)
            let client = try BridgeClient(configuration: configuration)
            let session = BridgeManagerSession(
                client: client,
                heartbeatIntervalMs: configuration.heartbeatIntervalMs,
                staleAfterMs: configuration.staleAfterMs
            )
            let model = ManagerViewModel(session: session)
            managerSession = session
            managerViewModel = model

            let root = ManagerRootView(model: model)
                .frame(minWidth: 1100, minHeight: 700)
            let hosting = NSHostingView(rootView: root)
            let window = makeWindow(
                title: "AEGIS Management Bridge — Manager",
                contentRect: NSRect(x: 0, y: 0, width: 1180, height: 840),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                minSize: NSSize(width: 1100, height: 700),
                contentView: hosting
            )
            self.window = window
            terminateOnLastWindowClose = true
            present(window)
            model.start()

            scheduleSmoke(exitCode: 0, message: { [weak model] in
                "UI_SMOKE_OK role=manager phase=\(model?.snapshot.phase.rawValue ?? "unknown")"
            })
        } catch let error as BridgeClientError {
            failStartup(error.explanation)
        } catch {
            failStartup("The manager configuration could not be created: \(error).")
        }
    }

    private func startAgent(pin: String) {
        let configuration = BridgeConfiguration.productionAgent(pin: pin)
        let server: BridgeAgentServer
        do {
            let created = try BridgeAgentServer(
                configuration: configuration,
                services: LockedServiceController(),
                presence: LivePresenceProvider()
            )
            try created.start()
            server = created
            agentServer = created
        } catch let error as BridgeAgentError {
            showAgentFailure(error.explanation)
            return
        } catch let error as BridgeStateError {
            showAgentFailure(error.startupExplanation)
            return
        } catch let error as BridgeSocketError {
            showAgentFailure(error.explanation)
            return
        } catch {
            showAgentFailure("The bridge agent could not start: \(error).")
            return
        }

        let model = AgentViewModel(server: server)
        agentViewModel = model
        let root = AgentRootView(model: model)
            .frame(minWidth: 760, minHeight: 570)
        let hosting = NSHostingView(rootView: root)
        let window = makeWindow(
            title: "AEGIS Management Bridge — Agent",
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .miniaturizable],
            minSize: NSSize(width: 760, height: 570),
            contentView: hosting
        )
        self.window = window
        terminateOnLastWindowClose = false
        present(window)

        scheduleSmoke(exitCode: 0, message: {
            "UI_SMOKE_OK role=agent listening=true uid=\(BridgeAccountPolicy.agent.uid)"
        })
    }

    private func showAgentFailure(_ message: String) {
        let model = AgentViewModel(server: nil, failureMessage: message)
        agentViewModel = model
        let root = AgentRootView(model: model)
            .frame(minWidth: 760, minHeight: 570)
        let hosting = NSHostingView(rootView: root)
        let window = makeWindow(
            title: "AEGIS Management Bridge — Agent (not running)",
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .miniaturizable],
            minSize: NSSize(width: 760, height: 570),
            contentView: hosting
        )
        self.window = window
        terminateOnLastWindowClose = true
        present(window)
        print("BRIDGE_AGENT_FAILED \(message)")
        fflush(stdout)
        scheduleSmoke(exitCode: 1, message: {
            "UI_SMOKE_FAILED role=agent listening=false failure=startup_refused"
        })
    }

    private func failStartup(_ message: String) {
        let root = BridgeFailureView(title: "Bridge startup refused", message: message)
        let hosting = NSHostingView(rootView: root)
        let window = makeWindow(
            title: "AEGIS Management Bridge",
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 330),
            styleMask: [.titled, .closable, .miniaturizable],
            minSize: NSSize(width: 540, height: 300),
            contentView: hosting
        )
        self.window = window
        terminateOnLastWindowClose = true
        present(window)
        print("BRIDGE_START_FAILED \(message)")
        fflush(stdout)
        if smoke {
            scheduleSmoke(exitCode: 1, message: { "UI_SMOKE_FAILED startup_refused" })
        }
    }

    private func makeWindow(
        title: String,
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        minSize: NSSize,
        contentView: NSView
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.minSize = minSize
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = contentView
        window.backgroundColor = NSColor(red: 0.05, green: 0.067, blue: 0.094, alpha: 1.0)
        window.center()
        return window
    }

    private func present(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func scheduleSmoke(exitCode: Int32, message: @escaping () -> String) {
        guard smoke else { return }
        let timer = Timer(timeInterval: 1.0, repeats: false) { _ in
            print(message())
            fflush(stdout)
            if exitCode == 0 {
                NSApp.terminate(nil)
            } else {
                exit(exitCode)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        smokeTimer = timer
    }

    private func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "About AEGIS Management Bridge",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Hide AEGIS Management Bridge",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit AEGIS Management Bridge",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appItem.submenu = appMenu
        return mainMenu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        terminateOnLastWindowClose
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        if terminateOnLastWindowClose {
            NSApp.terminate(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    private func cleanup() {
        guard !cleanedUp else { return }
        cleanedUp = true
        smokeTimer?.invalidate()
        smokeTimer = nil
        managerViewModel?.stop()
        agentServer?.stop()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        cleanup()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        cleanup()
    }
}

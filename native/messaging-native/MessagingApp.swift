import AppKit
import Foundation
import Darwin

@main
final class MessagingApp: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var status: NSTextField!
    private var permissionsButton: NSButton!
    private var startButton: NSButton!
    private var autoStartCheckbox: NSButton!
    private let autoStartKey = "AutomaticListenerStartupEnabled"
    private let launchMode = LaunchMode(arguments: Array(CommandLine.arguments.dropFirst()))
    private var permissionsPassed = false
    private var quitting = false

    private let worker = DispatchQueue(label: "com.aegis.messaging.fixed-ping")
    private var timer: DispatchSourceTimer?
    private let launchedAt = Date()
    private var preflightExitTimer: DispatchSourceTimer?

    static func main() {
        let app = NSApplication.shared
        let delegate = MessagingApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let item = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit AEGIS Fixed Ping",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        menu.addItem(item)
        NSApplication.shared.mainMenu = menu

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 320),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "AEGIS Fixed Ping"
        window.isReleasedWhenClosed = false

        let heading = NSTextField(labelWithString: "AEGIS Fixed Ping")
        heading.font = .boldSystemFont(ofSize: 20)
        let approvedAccount = Self.approvedHome() != nil
        let canListen = launchMode.canListen(approvedAccount: approvedAccount)
        let initialStatus: String
        switch launchMode {
        case .invalid: initialStatus = "Unrecognized launch arguments. Startup refused."
        case _ where !approvedAccount: initialStatus = "Run this app in the dedicated AEGIS account."
        case .preflightOnly: initialStatus = "Preflight only. The listener and replies are disabled in this launch."
        case .normal: initialStatus = "Check Messages permissions before starting the listener."
        }
        status = NSTextField(wrappingLabelWithString: initialStatus)
        status.setAccessibilityIdentifier("aegis.fixed-ping.status")

        permissionsButton = NSButton(title: "Check Messages permissions without sending",
                                     target: self, action: #selector(checkPermissions))
        permissionsButton.setAccessibilityIdentifier("aegis.fixed-ping.check-permissions")
        permissionsButton.isEnabled = launchMode.canCheckPermissions(approvedAccount: approvedAccount)

        startButton = NSButton(title: "Start fixed ping listener", target: self, action: #selector(startListener))
        startButton.isEnabled = false
        autoStartCheckbox = NSButton(checkboxWithTitle: "Start listener automatically at launch",
                                     target: self, action: #selector(changeAutoStart))
        autoStartCheckbox.state = UserDefaults.standard.bool(forKey: autoStartKey) ? .on : .off
        autoStartCheckbox.isEnabled = canListen

        let views: [NSView] = canListen
            ? [heading, status, permissionsButton, startButton, autoStartCheckbox]
            : [heading, status, permissionsButton]
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        window.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)

        if launchMode == .preflightOnly {
            let account = approvedAccount ? "PASS" : "WRONG_ACCOUNT"
            print("AEGIS_FIXED_PING mode=preflight-only account=\(account)")
            fflush(stdout)
            schedulePreflightExit(completion: nil)
        }
        if canListen && autoStartCheckbox.state == .on {
            runPreflight(startAfterPass: true)
        }
    }

    /// Bound a preflight-only process. The timer is rescheduled with the
    /// shorter completion deadline after a permission check finishes, so the
    /// process cannot linger after its work is complete.
    private func schedulePreflightExit(completion: Date?) {
        guard launchMode == .preflightOnly else { return }
        preflightExitTimer?.cancel()
        let now = Date()
        let delay = PreflightLifetime.remaining(
            launch: launchedAt.timeIntervalSince1970,
            completion: completion?.timeIntervalSince1970,
            now: now.timeIntervalSince1970)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            guard let self, !self.quitting else { return }
            self.preflightExitTimer?.cancel()
            self.preflightExitTimer = nil
            NSApp.terminate(nil)
        }
        preflightExitTimer = timer
        timer.resume()
    }

    @objc private func checkPermissions() {
        runPreflight(startAfterPass: false)
    }

    private func runPreflight(startAfterPass: Bool) {
        guard !quitting, permissionsButton.isEnabled, let home = Self.approvedHome(),
              launchMode.canCheckPermissions(approvedAccount: true) else { return }
        permissionsPassed = false
        permissionsButton.isEnabled = false
        startButton.isEnabled = false
        status.stringValue = "Checking Messages permissions without sending."
        worker.async {
            let result = PermissionCheck.run(databasePath: home + "/Library/Messages/chat.db")
            DispatchQueue.main.async {
                guard !self.quitting else { return }
                self.status.stringValue = result.summary
                self.permissionsPassed = result.passed
                self.permissionsButton.isEnabled = true
                let canStart = result.passed && self.launchMode.canListen(approvedAccount: true)
                self.startButton.isEnabled = canStart
                if self.launchMode == .preflightOnly {
                    self.schedulePreflightExit(completion: Date())
                }
                if canStart && startAfterPass && self.autoStartCheckbox.state == .on {
                    self.startListener()
                }
            }
        }
    }

    @objc private func changeAutoStart() {
        guard !quitting, launchMode.canListen(approvedAccount: Self.approvedHome() != nil) else { return }
        UserDefaults.standard.set(autoStartCheckbox.state == .on, forKey: autoStartKey)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        launchMode != .normal
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        worker.async {
            // Finish any in-flight reply before releasing its listener lock.
            self.timer?.cancel()
            self.timer = nil
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    private static func approvedHome() -> String? {
        guard getuid() == 502,
              geteuid() == 502,
              let account = getpwuid(502),
              String(cString: account.pointee.pw_name) == "AEGISaegis",
              String(cString: account.pointee.pw_dir) == "/Users/AEGISaegis" else { return nil }
        return "/Users/AEGISaegis"
    }

    private func update(_ message: String) {
        DispatchQueue.main.async {
            if !self.quitting { self.status.stringValue = message }
        }
    }

    @objc private func startListener() {
        guard !quitting, permissionsPassed, startButton.isEnabled, let home = Self.approvedHome(),
              launchMode.canListen(approvedAccount: true) else { return }
        startButton.isEnabled = false
        permissionsButton.isEnabled = false
        status.stringValue = "Initializing protected listener."
        worker.async { self.initialize(home: home) }
    }

    private func initialize(home: String) {
        do {
            let sender = try SenderConfiguration.load(path: home + "/Library/AEGIS Ping Runtime/sender.conf")
            let state = try ProtectedState(folder: home + "/Library/AEGIS Ping Bridge")
            let source = try CheckedMessageSource(path: home + "/Library/Messages/chat.db")
            let listener = try ListenerCore(source: source, state: state, sender: sender)
            let timer = DispatchSource.makeTimerSource(queue: worker)
            self.timer = timer
            timer.schedule(deadline: .now(), repeating: .seconds(2))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                do {
                    let result = try listener.tick(now: DispatchTime.now().uptimeNanoseconds) {
                        try FixedReply.send(to: sender)
                    }
                    if result == .replied { self.update("Running. Fixed reply submitted.") }
                } catch {
                    self.timer?.cancel()
                    self.timer = nil
                    if case FixedReplyError.deliveryUnknown = error {
                        self.update("Reply delivery unknown. Listener stopped. No automatic retry.")
                    } else {
                        self.update("Listener stopped safely. No automatic reply retry.")
                    }
                }
            }
            update("Running. Accepting authorized AEGIS PING only.")
            timer.resume()
        } catch {
            update("Initialization refused. Check permissions and protected state.")
        }
    }
}

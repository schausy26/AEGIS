import AppKit
import Darwin

/// A standalone, non-installing attribution experiment, with no automation.
@main @MainActor final class ProbeApp: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var status: NSTextField!
    private var button: NSButton!

    static func main() {
        let app = NSApplication.shared
        let delegate = ProbeApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 230),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "AEGIS Messaging Access Probe"
        window.center()
        let title = NSTextField(labelWithString: "AEGIS · MESSAGING ACCESS PROBE")
        title.font = .boldSystemFont(ofSize: 19)
        let explanation = NSTextField(wrappingLabelWithString: "Checks whether this native app can open the AEGIS account’s Messages database read-only. It does not read messages, send replies, or start a service. Run only after explicit approval.")
        status = NSTextField(wrappingLabelWithString: "Not checked.")
        status.setAccessibilityIdentifier("aegis.messaging.probe.status")
        button = NSButton(title: "Check read-only access", target: self, action: #selector(checkAccess))
        button.setAccessibilityIdentifier("aegis.messaging.probe.check")
        let stack = NSStackView(views: [title, explanation, status, button])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 22)
        ])
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func checkAccess() {
        let uid = geteuid()
        guard let account = getpwuid(uid), let name = account.pointee.pw_name,
              ProbeCore.allowedAccount(uid: uid, username: String(cString: name)),
              let directory = account.pointee.pw_dir else {
            status.stringValue = "Not checked: run this app in the dedicated AEGIS account."
            return
        }
        let path = String(cString: directory) + "/Library/Messages/chat.db"
        button.isEnabled = false
        status.stringValue = "Checking read-only access…"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let outcome = ProbeCore.checkSQLite(at: path)
            DispatchQueue.main.async {
                guard let self else { return }
                switch outcome {
                case .success: self.status.stringValue = "Read-only metadata check passed. No messages were read."
                case .fileUnavailable(let code): self.status.stringValue = "File metadata unavailable (OS code \(code)). No messages were read."
                case .notRegular: self.status.stringValue = "Target is not a regular file. No messages were read."
                case .sqliteFailure(let code): self.status.stringValue = "Read-only SQLite check failed (code \(code)). No message content was read."
                }
                self.button.isEnabled = true
            }
        }
    }
}

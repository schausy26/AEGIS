import AppKit

let host = geteuid() == 502
guard host || geteuid() == 501 else { exit(1) }
if CommandLine.arguments.dropFirst().first == "--check" && !host {
    let result = read_status()
    print(result < 0 ? "UID 502 status unavailable or stale" : summary(result))
    exit(result < 0 ? 2 : 0)
}

func summary(_ bits: Int32) -> String {
    ["Freebuff", "Fixed Ping", "Conversation Pilot"].enumerated().map { i, name in
        name + "   ·   " + (bits & (1 << i) != 0 ? "Open" : "Not observed")
    }.joined(separator: "\n")
}

@MainActor func sample() -> Int32 {
    var bits: Int32 = 0
    for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
        guard let id = app.bundleIdentifier else { continue }
        if id == "com.freebuff.desktop" { bits |= 1 }
        if id == "com.aegis.messaging.fixed-ping-login.dev" { bits |= 2 }
        if id.hasPrefix("com.aegis.phase25.pilot.") { bits |= 4 }
    }
    return bits
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 460,height: 270),
                      styleMask: [.titled,.closable,.miniaturizable], backing: .buffered, defer: false)
window.title = "AEGIS Account Status"
window.isReleasedWhenClosed = false
@MainActor func label(_ text: String, _ y: CGFloat, _ size: CGFloat, _ height: CGFloat) -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: text)
    field.frame = NSRect(x: 24,y: y,width: 412,height: height)
    field.font = .systemFont(ofSize: size, weight: size > 18 ? .semibold : .regular)
    window.contentView?.addSubview(field)
    return field
}
let title = label(host ? "Sharing app status with the owner" : "AEGISaegis  ·  UID 502", 210, 22, 34)
let details = label("", 96, 17, 98)
let note = label(host
    ? "Only these three app indicators are shared. Leave this window open when switching accounts. Close to stop."
    : "App presence only. Listener health and remote access are unverified. Readings expire after 15 seconds.", 12, 13, 70)
note.textColor = .secondaryLabelColor
let directoryFD = host ? start_status() : -1
@MainActor func refresh() {
    var flags = host ? sample() : read_status()
    if host && (directoryFD < 0 || publish_status(directoryFD, UInt8(flags)) != 0) {
        title.stringValue = "Sharing unavailable"
        flags = -1
    }
    if host && flags >= 0 { title.stringValue = "Sharing app status with the owner" }
    details.stringValue = flags >= 0 ? summary(flags) : (host
        ? "Check for another copy. Close and reopen to retry."
        : "No fresh reading. Open AEGIS Account Status in the AEGISaegis session.")
}
class Delegate: NSObject, NSWindowDelegate {
    @MainActor @objc func tick(_ timer: Timer) { refresh() }
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}
let delegate = Delegate()
window.delegate = delegate
refresh()
let timer = Timer.scheduledTimer(timeInterval: 5, target: delegate, selector: #selector(Delegate.tick(_:)), userInfo: nil, repeats: true)
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()

import AppKit
import Darwin
import Foundation

enum PilotMode: Equatable {
    case preflight, conversation, invalid

    init(_ args: [String]) {
        switch args {
        case [], ["--preflight-only"]: self = .preflight
        case ["--enable-conversation"]: self = .conversation
        default: self = .invalid
        }
    }
}

final class PilotMessagingTransport: MessagingTransportAdapter {
    private let source: CheckedMessageSource
    private(set) var stopped = false

    init(source: CheckedMessageSource) {
        self.source = source
    }

    func markDeliveryStopped() {
        stopped = true
    }

    func verifyInput() -> Bool {
        guard !stopped else { return false }
        guard (try? source.verify()) != nil else {
            stopped = true
            return false
        }
        return true
    }

    func submit(recipient: String, body: String,
                deadline: DispatchTime?) -> MessagingTransportOutcome {
        guard verifyInput() else { return .failed }
        let result = PilotReply.submit(recipient: recipient, body: body, deadline: deadline)
        switch result {
        case .submitted: return .submitted
        case .failed: stopped = true; return .failed
        case .unknown: stopped = true; return .unknown
        }
    }
}

enum PilotReply {
    static func source(to recipient: String, answer: String) throws -> String {
        guard SyntheticConversationContext.validReply(answer) else { throw FixedReplyError.invalidSender }
        let escaped = answer.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = try FixedReply.replyScript(to: recipient)
        let fixed = "send \"AEGIS ONLINE\" to selectedParticipant"
        guard script.components(separatedBy: fixed).count == 2 else { throw FixedReplyError.invalidSender }
        return script.replacingOccurrences(of: fixed, with: "send \"AEGIS AI: \(escaped)\" to selectedParticipant")
    }

    static func submit(recipient: String, body: String, deadline: DispatchTime?) -> SyntheticMessagingRoute.Submission {
        do {
            if let deadline {
                let script = try source(to: recipient, answer: body)
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline.uptimeNanoseconds else { return .failed }
                try FixedReply.run(Data(script.utf8), budget: min(15_000_000_000, deadline.uptimeNanoseconds - now))
            } else {
                try FixedReply.send(to: recipient)
            }
            return .submitted
        } catch let failure as FixedReply.HelperFailure {
            return failure.wroteInput ? .unknown : .failed
        } catch FixedReplyError.deliveryUnknown {
            return .unknown
        } catch {
            return .failed
        }
    }
}

@main
final class PilotApp: NSObject, NSApplicationDelegate {
    private static let home = "/Users/AEGISaegis"
    private let mode = PilotMode(Array(CommandLine.arguments.dropFirst()))
    private let worker = DispatchQueue(label: "com.aegis.conversation-pilot")
    private var route: SyntheticMessagingRoute?
    private var timer: DispatchSourceTimer?
    private var runningWindow: NSWindow?
    private let launchedAt = Date()

    static func main() throws {
        if Array(CommandLine.arguments.dropFirst()) == ["--service"] {
            exit(ServiceAgent.run())
        }
        if Array(CommandLine.arguments.dropFirst()) == ["--candidate-selftest"] {
            let answer = "e\u{0301} \"quoted\" \\ value"
            let script = try PilotReply.source(to: "+16125550123", answer: answer)
            precondition(PilotMode([]) == .preflight && PilotMode(["--enable-conversation"]) == .conversation)
            precondition(PilotMode(["--enable-conversation", "--preflight-only"]) == .invalid)
            precondition(script.contains("AEGIS AI:") && script.contains("Participant handle mismatch"))
            let input = Pipe()
            let compiler = Process()
            compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".scpt")
            defer { try? FileManager.default.removeItem(at: file) }
            compiler.arguments = ["-o", file.path, "-"]
            compiler.standardInput = input
            compiler.standardOutput = FileHandle.nullDevice
            compiler.standardError = FileHandle.nullDevice
            try compiler.run()
            try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
            try input.fileHandleForWriting.close()
            compiler.waitUntilExit()
            precondition(compiler.terminationStatus == 0)
            print("phase25 stage=opt_in_and_reply_compile result=PASS")
            try PilotCandidateQualification.run()
            try ServiceCoreTests.run()
            try ServiceLifecycleTests.run()
            return
        }
        let app = NSApplication.shared
        let delegate = PilotApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard getuid() == 502, geteuid() == 502, let entry = getpwuid(502),
              String(cString: entry.pointee.pw_name) == "AEGISaegis",
              String(cString: entry.pointee.pw_dir) == Self.home, mode != .invalid else {
            status("Startup refused. Use the dedicated account and valid arguments.")
            return
        }
        if mode == .preflight {
            let delay = PreflightLifetime.remaining(
                launch: launchedAt.timeIntervalSince1970, completion: nil,
                now: Date().timeIntervalSince1970)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.mode == .preflight else { return }
                NSApp.abortModal()
                NSApp.terminate(nil)
            }
        }
        let mainMenu = NSMenu()
        let menuEntry = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit AEGIS Conversation Pilot",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menuEntry.submenu = appMenu
        mainMenu.addItem(menuEntry)
        NSApp.mainMenu = mainMenu
        let prompt = NSAlert()
        prompt.messageText = "AEGIS Conversation Pilot"
        prompt.informativeText = "Run the no-send Messages preflight for this signed candidate."
        prompt.addButton(withTitle: "Run preflight")
        prompt.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        guard prompt.runModal() == .alertFirstButtonReturn else { NSApp.terminate(nil); return }
        worker.async {
            let check = PermissionCheck.run(databasePath: Self.home + "/Library/Messages/chat.db")
            DispatchQueue.main.async {
                guard check.passed, self.mode == .conversation else { self.status(check.summary); return }
                let approval = NSAlert()
                approval.messageText = "Start the opt-in conversation pilot?"
                approval.informativeText = check.summary + "\n\nStop Fixed Ping and verify the shared lock is free before continuing."
                approval.addButton(withTitle: "Start pilot")
                approval.addButton(withTitle: "Quit")
                if approval.runModal() == .alertFirstButtonReturn {
                    self.worker.async { self.start() }
                } else { NSApp.terminate(nil) }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        worker.async {
            self.timer?.cancel()
            self.timer = nil
            self.route?.invalidateContext()
            self.route = nil
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    private func status(_ detail: String) {
        let alert = NSAlert()
        alert.messageText = "AEGIS Conversation Pilot"
        alert.informativeText = detail
        alert.addButton(withTitle: "Quit")
        if mode == .preflight {
            let delay = PreflightLifetime.remaining(
                launch: launchedAt.timeIntervalSince1970,
                completion: Date().timeIntervalSince1970,
                now: Date().timeIntervalSince1970)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSApp.abortModal()
            }
        }
        alert.runModal()
        NSApp.terminate(nil)
    }

    private func start() {
        do {
            let recipient = try SenderConfiguration.load(path: Self.home + "/Library/AEGIS Ping Runtime/sender.conf")
            let replay = try ProtectedState(folder: Self.home + "/Library/AEGIS Ping Bridge")
            let source = try CheckedMessageSource(path: Self.home + "/Library/Messages/chat.db")
            var cursor = try source.initialCursor()
            var lastPing: DispatchTime?
            let transport = PilotMessagingTransport(source: source)
            let crimson = PilotCrimson()
            let router = ServiceRouter(providers: [crimson])
            ServiceLogger.emit(event: .startup, fields: [
                ("capability", crimson.health.id.rawValue),
                ("state", crimson.health.state.rawValue),
                ("read_only", crimson.health.readOnly ? "true" : "false"),
            ])
            let route = SyntheticMessagingRoute(approvedSender: recipient, replay: replay, askEnabled: true,
                naturalLanguage: router.admits,
                respond: { prompt, history, budget in
                    guard let reply = try router.respond(prompt, history: history, budget: budget) else {
                        return PilotCrimson.disabledReply
                    }
                    return reply
                },
                fakeSend: { recipient, body, deadline in
                    switch transport.submit(recipient: recipient, body: body, deadline: deadline) {
                    case .submitted: return .submitted
                    case .failed: return .failed
                    case .unknown: return .unknown
                    }
                }) { [weak self] event in
                    print("phase25 stage=route result=\(event.rawValue)")
                    fflush(stdout)
                    if event == .deliveryFailed || event == .deliveryUncertain {
                        transport.markDeliveryStopped()
                        self?.worker.async { [weak self] in
                            self?.timer?.cancel()
                            self?.route?.invalidateContext()
                            DispatchQueue.main.async { [weak self] in
                                self?.status("Pilot stopped after a reply submission failure or uncertain outcome.")
                            }
                        }
                    }
                }
            self.route = route
            let timer = DispatchSource.makeTimerSource(queue: worker)
            self.timer = timer
            timer.schedule(deadline: .now(), repeating: .seconds(2))
            timer.setEventHandler { [weak self] in
                do {
                    for (row, message) in try source.poll(after: cursor, sender: recipient) {
                        cursor = row
                        if MessagePolicy.accepts(message, approvedSender: recipient) {
                            let now = DispatchTime.now()
                            if let previous = lastPing, now < previous + .seconds(5) { continue }
                            lastPing = now
                        }
                        route.receive(message)
                    }
                } catch {
                    self?.timer?.cancel()
                    self?.route?.invalidateContext()
                    DispatchQueue.main.async { self?.status("Pilot stopped. Protected input was refused.") }
                }
            }
            timer.resume()
            DispatchQueue.main.async {
                let bounds = NSRect(x: 0, y: 0, width: 440, height: 92)
                let window = NSWindow(contentRect: bounds, styleMask: [.titled, .miniaturizable],
                                      backing: .buffered, defer: false)
                window.title = "AEGIS Conversation Pilot"
                let label = NSTextField(labelWithString: "Pilot running. Press Command–Q to stop.")
                label.frame = bounds.insetBy(dx: 24, dy: 35)
                window.contentView?.addSubview(label)
                window.center()
                window.makeKeyAndOrderFront(nil)
                self.runningWindow = window
            }
            print("phase25 stage=app_listener result=READY")
            fflush(stdout)
        } catch {
            DispatchQueue.main.async { self.status("Pilot startup refused. Check the listener lock and protected state.") }
        }
    }

}

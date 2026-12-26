import AppKit
import ApplicationServices
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import Foundation

/// All screen observation and action are constrained to this process's own
/// fixture window. Nothing can select another application, URL or coordinate.
@main @MainActor final class FixtureApp: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var status: NSTextField!
    private var runButton: NSButton!
    private var actionButton: NSButton!
    private var busy = false
    private var policy = RunPolicy()
    private var completed = false
    private var request: LimitedResponse?
    private var runGeneration = 0
    private let fixtureTitle = "AEGIS Isolated Automation Fixture"

    static func main() {
        let app = NSApplication.shared
        let delegate = FixtureApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        withExtendedLifetime(delegate) {}
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = fixtureTitle
        window.center()
        let title = NSTextField(labelWithString: "AEGIS · ISOLATED TEST")
        title.font = NSFont.boldSystemFont(ofSize: 23)
        let explanation = NSTextField(wrappingLabelWithString: "This fixture can only press its own test button. No other app is controlled. Screen and Accessibility permission are required for this test.")
        status = NSTextField(labelWithString: "Fixture status: waiting")
        status.setAccessibilityIdentifier("aegis.fixture.status")
        actionButton = NSButton(title: "Run test action", target: self, action: #selector(testAction))
        actionButton.setAccessibilityIdentifier("aegis.fixture.button")
        runButton = NSButton(title: "Start local fixture test", target: self, action: #selector(start))
        let cancel = NSButton(title: "Cancel test", target: self, action: #selector(cancelTest))
        let access = NSButton(title: "Request Accessibility", target: self, action: #selector(requestAccessibility))
        let screen = NSButton(title: "Request Screen Recording", target: self, action: #selector(requestScreen))
        let capture = NSButton(title: "Test capture only", target: self, action: #selector(testCapture))
        let controls = NSStackView(views: [cancel, capture])
        controls.orientation = .horizontal; controls.spacing = 12
        let stack = NSStackView(views: [title, explanation, status, actionButton, runButton, controls, access, screen])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24)])
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    @objc private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
    @objc private func requestScreen() { _ = CGRequestScreenCaptureAccess() }
    @objc private func testAction() {
        completed = true
        status.stringValue = "Fixture status: complete"
    }
    @objc private func testCapture() {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else { status.stringValue = "Screen Recording permission unavailable"; return }
        busy = true; runButton.isEnabled = false; runGeneration += 1
        let generation = runGeneration
        let windowID = CGWindowID(window.windowNumber)
        log("capture_test", "started")
        Task {
            do {
                _ = try await captureFixture(windowID: windowID, generation: generation)
                guard busy && generation == runGeneration else { return }
                log("capture_test", "success"); finish("Capture test succeeded")
            } catch {
                guard busy && generation == runGeneration else { return }
                log("capture_test", "failed"); finish("Capture test failed")
            }
        }
    }
    @objc private func cancelTest() {
        guard busy else { return }
        runGeneration += 1
        request?.cancel()
        request = nil
        log("run_done", "cancelled")
        finish("Test canceled")
    }
    @objc private func start() {
        guard !busy else { return }
        guard AXIsProcessTrusted() else { status.stringValue = "Accessibility permission unavailable"; return }
        guard CGPreflightScreenCaptureAccess() else { status.stringValue = "Screen Recording permission unavailable"; return }
        guard !completed else { status.stringValue = "Fixture already complete; reopen for a new test"; return }
        busy = true; runButton.isEnabled = false; policy = RunPolicy(); runGeneration += 1
        log("run_start", "started")
        let windowID = CGWindowID(window.windowNumber)
        let generation = runGeneration
        Task { await self.observeAndPlan(windowID: windowID, generation: generation) }
    }
    private func observeAndPlan(windowID: CGWindowID, generation: Int) async {
        do {
            let image = try await captureFixture(windowID: windowID, generation: generation)
            guard busy && generation == runGeneration else { return }
            let png = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else { throw FixtureError.captureFailed }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw FixtureError.captureFailed }
            log("observe", "fixture_window")
            let model = LimitedResponse(); request = model
            let result: Data = try await withCheckedThrowingContinuation { continuation in
                model.generate(image: png as Data) { continuation.resume(with: $0) }
            }
            guard busy && generation == runGeneration else { return }
            request = nil
            let decision = try Decision.decode(result)
            log("plan", decision.action.rawValue)
            let shouldAct = try policy.accept(decision.action, observedCompleted: observedCompleted())
            if shouldAct {
                guard let element = try await findFixtureElementWithRetry("aegis.fixture.button", generation: generation) else { throw FixtureError.accessibilityTargetUnavailable }
                guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { throw FixtureError.actionFailed }
                log("act", "fixture_button")
                try await Task.sleep(nanoseconds: 150_000_000)
                guard busy && generation == runGeneration else { return }
                guard observedCompleted() else { throw PolicyError.verificationFailed }
                log("verify", "completed")
                try policy.completeIfVerified(observedCompleted: true)
                guard completed else { throw PolicyError.verificationFailed }
                log("run_done", "success"); finish("Verified: fixture action completed")
            } else {
                guard observedCompleted(), completed else { throw PolicyError.verificationFailed }
                log("run_done", "success"); finish("Verified: fixture action completed")
            }
        } catch {
            guard busy && generation == runGeneration else { return }
            // Never log model text, screenshots, app contents, or arbitrary errors.
            let category: String
            switch error {
            case FixtureError.captureFailed: category = "capture_failed"
            case FixtureError.targetUnavailable: category = "capture_target_unavailable"
            case FixtureError.accessibilityTargetUnavailable: category = "accessibility_target_unavailable"
            case FixtureError.actionFailed: category = "accessibility_action_failed"
            case PolicyError.verificationFailed: category = "verification_failed"
            default: category = "planning_or_transport_failed"
            }
            log("run_done", category); finish("Test failed: \(category)")
        }
    }
    private func captureFixture(windowID: CGWindowID, generation: Int) async throws -> CGImage {
        var lastError = FixtureError.captureFailed
        for attempt in 0..<3 {
            guard busy && generation == runGeneration else { throw CancellationError() }
            if !window.isOnActiveSpace {
                // Move only our own fixture window. Never select a substitute
                // target when ScreenCaptureKit cannot see the expected one.
                window.collectionBehavior.insert(.moveToActiveSpace)
                window.makeKeyAndOrderFront(nil)
                NSApplication.shared.activate(ignoringOtherApps: true)
                log("capture_recovery", "activate_own_window")
                try await Task.sleep(nanoseconds: 200_000_000)
                guard busy && generation == runGeneration else { throw CancellationError() }
            }
            let currentID = CGWindowID(window.windowNumber)
            log("capture_context", "attempt_\(attempt + 1)_id_\(windowID)_current_\(currentID)_pid_\(getpid())_visible_\(window.isVisible)_active_space_\(window.isOnActiveSpace)_app_active_\(NSApp.isActive)")
            guard currentID == windowID else {
                log("capture_lookup", "stale_window_id")
                throw FixtureError.targetUnavailable
            }
            do {
                let content: SCShareableContent
                do {
                    content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                } catch {
                    log("capture_lookup", "onscreen_enumeration_failed")
                    throw error
                }
                guard busy && generation == runGeneration else { throw CancellationError() }
                guard let target = content.windows.first(where: {
                    $0.windowID == windowID && $0.owningApplication?.processID == getpid()
                }) else {
                    // Only categorical facts about this fixture; never log other
                    // windows, titles, application identities, or screenshots.
                    let idSeen = content.windows.contains { $0.windowID == windowID }
                    let pidSeen = content.windows.contains { $0.owningApplication?.processID == getpid() }
                    let wrongOwner = content.windows.contains { $0.windowID == windowID && $0.owningApplication?.processID != getpid() }
                    log("capture_lookup", "onscreen_id_\(idSeen)_owner_\(pidSeen)_wrong_owner_\(wrongOwner)")
                    do {
                        let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                        guard busy && generation == runGeneration else { throw CancellationError() }
                        let exact = all.windows.contains { $0.windowID == windowID && $0.owningApplication?.processID == getpid() }
                        log("capture_lookup", "all_exact_\(exact)_visible_\(window.isVisible)")
                    } catch {
                        log("capture_lookup", "all_lookup_failed")
                    }
                    throw FixtureError.targetUnavailable
                }
                log("capture_lookup", "onscreen_exact_match")
                guard busy && generation == runGeneration else { throw CancellationError() }
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let config = SCStreamConfiguration()
                config.width = 640; config.height = 360; config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard busy && generation == runGeneration else { throw CancellationError() }
                log("capture_image", "success")
                return image
            } catch is CancellationError {
                throw CancellationError()
            } catch FixtureError.targetUnavailable {
                lastError = .targetUnavailable
                log("capture_error", "target_unavailable")
            } catch {
                lastError = .captureFailed
                let nsError = error as NSError
                if nsError.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" {
                    log("capture_error", "sck_\(nsError.code)")
                } else {
                    log("capture_error", "other")
                }
            }
            log("capture_retry", "attempt_\(attempt + 1)")
            if attempt < 2 { try await Task.sleep(nanoseconds: 200_000_000) }
        }
        throw lastError
    }
    private func observedCompleted() -> Bool {
        guard let element = findFixtureElement("aegis.fixture.status") else { return false }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String else { return false }
        return text == "Fixture status: complete"
    }
    private func findFixtureElementWithRetry(
        _ identifier: String,
        generation: Int
    ) async throws -> AXUIElement? {
        for attempt in 1...3 {
            guard busy && generation == runGeneration else {
                throw CancellationError()
            }

            if let element = findFixtureElement(identifier) {
                if attempt > 1 {
                    log("accessibility_lookup", "recovered_attempt_\(attempt)")
                }
                return element
            }

            let root = AXUIElementCreateApplication(getpid())
            var windows: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(
                root, kAXWindowsAttribute as CFString, &windows
            )

            let visibility = window.isVisible ? "visible" : "hidden"
            log("accessibility_lookup",
                "attempt_\(attempt)_ax_\(result.rawValue)_\(visibility)")

            if attempt < 3 {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        return nil
    }

    private func findFixtureElement(_ identifier: String) -> AXUIElement? {
        let root = AXUIElementCreateApplication(getpid())
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty && visited < 256 {
            let (element, depth) = queue.removeFirst(); visited += 1
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value) == .success,
               (value as? String) == identifier { return element }
            if depth < 8 {
                var children: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
                   let values = children as? [AXUIElement] { queue.append(contentsOf: values.map { ($0, depth + 1) }) }
            }
        }
        return nil
    }
    private func finish(_ message: String) {
        busy = false; runButton.isEnabled = true; status.stringValue = message
    }
    private func log(_ event: String, _ result: String) {
        let object: [String: Any] = ["event": event, "result": result, "timestamp": Int(Date().timeIntervalSince1970)]
        if let data = try? JSONSerialization.data(withJSONObject: object), let text = String(data: data, encoding: .utf8) {
            fputs(text + "\n", stderr)
        }
    }
    enum FixtureError: Error { case targetUnavailable, captureFailed, accessibilityTargetUnavailable, actionFailed }
}

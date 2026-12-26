import AppKit
import ApplicationServices

enum PageError: String, LocalizedError, Equatable {
    case permission = "Allow AEGIS Voice in Privacy & Security → Accessibility, or use the AEGIS Chrome extension bridge, then retry."
    case chrome = "Open Chrome with the World History course tab, then retry."
    case wrongPage = "Only World History course pages can be read. Open the course page and sign in."
    case unreadable = "Chrome's page could not be read. Open the World History course tab, keep Chrome visible, and retry."
    case changed = "Chrome changed while reading. Please try again."
    case empty = "No readable course text. Wait for the page to load and retry."
    case timeout = "Chrome took too long. Wait for the page to load and try again."
    var errorDescription: String? { rawValue }
}

struct PageText {
    private(set) var lines: [String] = []
    private(set) var length = 0
    var full: Bool { length >= 2400 || lines.count >= 80 }
    var text: String { lines.joined(separator: "\n") }

    static func allowed(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == HistorySession.materials.host,
              parts.user == nil, parts.password == nil, parts.port == nil else { return false }
        var path = parts.percentEncodedPath
        if path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let base = HistorySession.coursePath
        return path == base || path == base + "/materials" ||
            path == base + "/assignments" || path == base + "/agenda"
    }

    mutating func add(_ value: String, frame: CGRect, viewport: CGRect) {
        guard !full, !frame.isEmpty, viewport.intersects(frame) else { return }
        let line = value.prefix(400).split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        guard !line.isEmpty, lines.last != line else { return }
        let clipped = String(line.prefix(2400 - length))
        lines.append(clipped)
        length += clipped.count + 1
    }
}

enum CoursePage {
    private static func attr(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func bounds(_ node: AXUIElement) -> CGRect? {
        var rect = CGRect.zero
        if let raw = attr(node, "AXFrame"), CFGetTypeID(raw) == AXValueGetTypeID(),
           AXValueGetValue(raw as! AXValue, .cgRect, &rect) { return rect }
        guard let pos = attr(node, "AXPosition"), let size = attr(node, "AXSize"),
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &rect.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &rect.size) else { return nil }
        return rect
    }

    private static func address(_ node: AXUIElement) -> URL? {
        guard let raw = attr(node, "AXURL") else { return nil }
        if CFGetTypeID(raw) == CFURLGetTypeID() {
            let cf = raw as! CFURL
            if let string = CFURLGetString(cf) as String? { return URL(string: string) }
            return nil
        }
        if let url = raw as? URL { return url }
        if let string = raw as? String { return URL(string: string) }
        return nil
    }

    private static func children(_ node: AXUIElement) -> [AXUIElement] {
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(node, "AXChildren" as CFString, 0, 512, &array) == .success
        else { return [] }
        return array as? [AXUIElement] ?? []
    }

    private static func appWindows(_ app: AXUIElement) -> [AXUIElement] {
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(app, "AXWindows" as CFString, 0, 32, &array) == .success
        else { return [] }
        return array as? [AXUIElement] ?? []
    }

    private static func windows(_ app: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        func add(_ window: AXUIElement) {
            guard attr(window, "AXMinimized") as? Bool != true else { return }
            guard !result.contains(where: { CFEqual($0, window) }) else { return }
            result.append(window)
        }
        if let raw = attr(app, "AXFocusedWindow"), CFGetTypeID(raw) == AXUIElementGetTypeID() {
            add(raw as! AXUIElement)
        }
        if let raw = attr(app, "AXMainWindow"), CFGetTypeID(raw) == AXUIElementGetTypeID() {
            add(raw as! AXUIElement)
        }
        for window in appWindows(app) { add(window) }
        return result
    }

    private static func findWebArea(in window: AXUIElement, deadline: ContinuousClock.Instant) -> AXUIElement? {
        var stack = [window]
        var visited = 0
        while let node = stack.popLast(), visited < 2000 {
            if Task.isCancelled || ContinuousClock.now >= deadline { return nil }
            visited += 1
            let role = attr(node, "AXRole") as? String
            if role == "AXWebArea" { return node }
            if ["AXToolbar", "AXMenuBar", "AXMenu"].contains(role) { continue }
            let kids = children(node)
            if !kids.isEmpty { stack.append(contentsOf: kids.reversed()) }
        }
        return nil
    }

    private static func collectText(_ doc: AXUIElement, viewport: CGRect, into page: inout PageText,
                                    deadline: ContinuousClock.Instant) throws {
        var stack = Array(children(doc).reversed())
        var visited = 0
        while let node = stack.popLast(), !page.full, visited < 4000 {
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline { throw PageError.timeout }
            visited += 1
            guard let role = attr(node, "AXRole") as? String else { continue }
            if ["AXWebArea", "AXTextField", "AXTextArea", "AXComboBox", "AXMenu", "AXMenuItem",
                "AXDialog", "AXButton", "AXCheckBox", "AXRadioButton"].contains(role) { continue }
            if role == "AXStaticText" {
                guard let rect = bounds(node), viewport.intersects(rect),
                      let value = attr(node, "AXValue") as? String else { continue }
                page.add(value, frame: rect, viewport: viewport)
            } else {
                let kids = children(node)
                if !kids.isEmpty { stack.append(contentsOf: kids.reversed()) }
            }
        }
    }

    static func read() throws -> String {
        guard AXIsProcessTrusted() else { throw PageError.permission }
        guard let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first
        else { throw PageError.chrome }
        let app = AXUIElementCreateApplication(chrome.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        // Chrome builds its accessibility tree only after a client requests it.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let deadline = ContinuousClock.now + .seconds(4)
        var lastError = PageError.wrongPage
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let candidates = windows(app)
            if candidates.isEmpty {
                lastError = .chrome
                Thread.sleep(forTimeInterval: 0.15)
                continue
            }
            for window in candidates {
                if ContinuousClock.now >= deadline { break }
                guard let doc = findWebArea(in: window, deadline: deadline) else { continue }
                guard let url = address(doc) else { lastError = .unreadable; continue }
                guard PageText.allowed(url) else { lastError = .wrongPage; continue }
                guard let viewport = bounds(doc), !viewport.isEmpty else { lastError = .unreadable; continue }
                if attr(doc, "AXLoaded") as? Bool == false {
                    lastError = .timeout
                    continue
                }
                var page = PageText()
                try collectText(doc, viewport: viewport, into: &page, deadline: deadline)
                if !page.lines.isEmpty {
                    try Task.checkCancellation()
                    guard address(doc) == url, bounds(doc) == viewport,
                          attr(doc, "AXLoaded") as? Bool != false,
                          attr(window, "AXMinimized") as? Bool != true else { throw PageError.changed }
                    return page.text
                }
                lastError = .empty
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw lastError
    }
}

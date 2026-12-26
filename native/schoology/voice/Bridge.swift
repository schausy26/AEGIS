import Foundation

enum BridgeError: String, LocalizedError, Equatable {
    case unavailable = "The AEGIS Chrome extension bridge is not connected. Keep Chrome open with the extension enabled, then retry."
    case invalid = "The Chrome extension returned invalid page data. No answer was drafted."
    case notOpen = "Open the World History course page in Chrome, then retry."
    case wrongPage = "Only World History course pages can be read. Open the course page in Chrome and sign in."
    case timeout = "Chrome took too long to read the page. Wait for it to load and retry."
    case empty = "The page has no readable course content yet. Wait for it to load and retry."
    var errorDescription: String? { rawValue }
}

struct CourseAssignment: Decodable {
    let title: String
    let deadline: String
    let url: String?
}

struct CourseDeadline: Decodable {
    let text: String
    let title: String
    let url: String?
}

struct CourseFolder: Decodable {
    let name: String
    let url: String?
}

struct CourseAgendaEntry: Decodable {
    let day: String
    let type: String
    let description: String
}

struct CourseSource: Decodable {
    let text: String
    let url: String
}

private func validText(_ value: String, max: Int, multiline: Bool = false) -> Bool {
    guard value.count <= max else { return false }
    for scalar in value.unicodeScalars {
        if scalar.value == 0x0A || scalar.value == 0x09 {
            if !multiline { return false }
            continue
        }
        if scalar.value < 0x20 || scalar.value == 0x7F { return false }
    }
    return true
}

private func validWebURL(_ value: String) -> Bool {
    guard value.count <= 500, let url = URL(string: value), let scheme = url.scheme?.lowercased(),
          scheme == "https" || scheme == "http", url.user == nil, url.password == nil else { return false }
    return true
}

private func validAssignmentURL(_ value: String) -> Bool {
    value.range(of: #"^https://example\.schoology\.com/assignment/\d{1,20}/?$"#, options: .regularExpression) != nil
}

struct CoursePageData: Decodable {
    let url: String
    let title: String
    let course: String
    let scannedAt: Int
    let assignments: [CourseAssignment]
    let deadlines: [CourseDeadline]
    let folders: [CourseFolder]
    let agenda: [CourseAgendaEntry]
    let sources: [CourseSource]
    let text: String

    func validated(now: Date = Date()) throws -> CoursePageData {
        guard let pageURL = URL(string: url), PageText.allowed(pageURL) else { throw BridgeError.wrongPage }
        guard validText(title, max: 200), validText(course, max: 200),
              validText(text, max: 2400, multiline: true),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BridgeError.invalid }
        let current = Int64(now.timeIntervalSince1970 * 1000)
        guard Int64(scannedAt) <= current + 5000, Int64(scannedAt) >= current - 300000 else {
            throw BridgeError.invalid
        }
        guard assignments.count <= 80, deadlines.count <= 80, folders.count <= 80,
              agenda.count <= 120, sources.count <= 80 else { throw BridgeError.invalid }
        let days: Set<String> = ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY"]
        let types: Set<String> = ["DEADLINE", "CLASS ACTIVITY", "NO SCHOOL", "ASSESSMENT"]
        for item in assignments {
            guard validText(item.title, max: 300), !item.title.isEmpty,
                  validText(item.deadline, max: 200),
                  item.url == nil || validAssignmentURL(item.url!) else { throw BridgeError.invalid }
        }
        for item in deadlines {
            guard validText(item.text, max: 300), !item.text.isEmpty,
                  validText(item.title, max: 200),
                  item.url == nil || validWebURL(item.url!) else { throw BridgeError.invalid }
        }
        for item in folders {
            guard validText(item.name, max: 200), !item.name.isEmpty,
                  item.url == nil || (validWebURL(item.url!) && item.url!.hasPrefix("https://example.schoology.com/"))
            else { throw BridgeError.invalid }
        }
        for item in agenda {
            guard days.contains(item.day.uppercased()), types.contains(item.type),
                  validText(item.description, max: 500), !item.description.isEmpty else {
                throw BridgeError.invalid
            }
        }
        for item in sources {
            guard validText(item.text, max: 300), !item.text.isEmpty,
                  validWebURL(item.url) else { throw BridgeError.invalid }
        }
        return self
    }

    func prompt() -> String {
        var lines: [String] = []
        var used = 0
        func add(_ line: String) {
            guard used < 6000 else { return }
            let clipped = String(line.prefix(6000 - used))
            lines.append(clipped)
            used += clipped.count + 1
        }
        func clip(_ value: String, _ max: Int = 240) -> String {
            let clean = value.replacingOccurrences(of: "\n", with: " ")
            return clean.count > max ? String(clean.prefix(max)) + "…" : clean
        }
        add("World History page (read-only structured data from the AEGIS Chrome extension)")
        add("Page URL: \(clip(url, 300))")
        add("Page title: \(clip(title, 200))")
        add("Course: \(clip(course, 200))")
        add("Assignments detected: \(assignments.count)")
        if assignments.isEmpty { add("- none detected on the visible page") }
        for item in assignments.prefix(40) {
            add("- \(clip(item.title)) | Due: \(clip(item.deadline.isEmpty ? "not shown" : item.deadline, 160)) | \(item.url ?? "no link")")
        }
        add("Deadlines shown: \(deadlines.count)")
        if deadlines.isEmpty { add("- none detected on the visible page") }
        for item in deadlines.prefix(40) {
            add("- \(clip(item.text)) | \(item.title.isEmpty ? "no assignment label" : clip(item.title, 160)) | \(item.url ?? "no link")")
        }
        add("Course folders: \(folders.count)")
        if folders.isEmpty { add("- none detected on the visible page") }
        for item in folders.prefix(40) {
            add("- \(clip(item.name, 160)) | \(item.url ?? "no link")")
        }
        add("Weekly agenda entries: \(agenda.count)")
        if agenda.isEmpty { add("- none detected on the visible page") }
        for item in agenda.prefix(60) {
            add("- \(item.day) \(item.type): \(clip(item.description, 220))")
        }
        add("Source links: \(sources.count)")
        if sources.isEmpty { add("- none detected on the visible page") }
        for item in sources.prefix(40) {
            add("- \(clip(item.text, 160)) | \(item.url)")
        }
        add("Visible page excerpt:")
        add(text)
        return lines.joined(separator: "\n")
    }
}

enum CourseBridge {
    static var socketPath: String {
        FileManager.default.homeDirectoryForCurrentUser.path +
            "/Library/Application Support/AEGIS/Schoology/bridge.sock"
    }

    static func isAvailable() -> Bool {
        let path = socketPath
        let dir = (path as NSString).deletingLastPathComponent
        var directoryInfo = stat()
        guard lstat(dir, &directoryInfo) == 0,
              (directoryInfo.st_mode & 0o170000) == 0o040000,
              directoryInfo.st_uid == getuid(),
              (directoryInfo.st_mode & 0o077) == 0 else { return false }
        var socketInfo = stat()
        guard lstat(path, &socketInfo) == 0,
              (socketInfo.st_mode & 0o170000) == 0o140000,
              socketInfo.st_uid == getuid(),
              (socketInfo.st_mode & 0o077) == 0 else { return false }
        return true
    }

    private static func writeAll(_ fd: Int32, _ bytes: [UInt8], deadline: Date) throws {
        var offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            if Date() >= deadline { throw BridgeError.timeout }
            let written = bytes.withUnsafeBytes { raw -> Int in
                let pointer = raw.baseAddress!.advanced(by: offset)
                return send(fd, pointer, bytes.count - offset, 0)
            }
            if written > 0 { offset += written; continue }
            if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) { continue }
            throw BridgeError.unavailable
        }
    }

    private static func readExact(_ fd: Int32, _ count: Int, deadline: Date) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            try Task.checkCancellation()
            if Date() >= deadline { throw BridgeError.timeout }
            let received = output.withUnsafeMutableBytes { raw -> Int in
                let pointer = raw.baseAddress!.advanced(by: offset)
                return recv(fd, pointer, count - offset, 0)
            }
            if received > 0 { offset += received; continue }
            if received == 0 { throw BridgeError.unavailable }
            if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
            throw BridgeError.unavailable
        }
        return output
    }

    static func request(_ type: String, timeout: TimeInterval) throws -> Data {
        guard isAvailable() else { throw BridgeError.unavailable }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError.unavailable }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path) - 1
        guard !bytes.isEmpty, bytes.count <= capacity else { throw BridgeError.unavailable }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity + 1) { destination in
                for (index, byte) in bytes.enumerated() { destination[index] = CChar(bitPattern: byte) }
                destination[bytes.count] = 0
            }
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw BridgeError.unavailable }
        let deadline = Date().addingTimeInterval(timeout)
        var timeoutValue = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))
        let payload = try JSONSerialization.data(withJSONObject: ["v": 1, "type": type])
        guard payload.count >= 2, payload.count <= 4096 else { throw BridgeError.invalid }
        let body = Array(payload)
        let header = [UInt8(body.count & 0xFF), UInt8((body.count >> 8) & 0xFF),
                      UInt8((body.count >> 16) & 0xFF), UInt8((body.count >> 24) & 0xFF)]
        try writeAll(fd, header + body, deadline: deadline)
        let responseHeader = try readExact(fd, 4, deadline: deadline)
        let size = Int(responseHeader[0]) | Int(responseHeader[1]) << 8 |
            Int(responseHeader[2]) << 16 | Int(responseHeader[3]) << 24
        guard size > 1, size <= 262144 else { throw BridgeError.invalid }
        return Data(try readExact(fd, size, deadline: deadline))
    }

    static func readPage() throws -> CoursePageData {
        let data = try request("readPage", timeout: 15)
        struct Envelope: Decodable {
            let ok: Bool
            let error: String?
            let page: CoursePageData?
        }
        let envelope: Envelope
        do { envelope = try JSONDecoder().decode(Envelope.self, from: data) }
        catch { throw BridgeError.invalid }
        if !envelope.ok {
            switch envelope.error {
            case "not_open": throw BridgeError.notOpen
            case "wrong_page": throw BridgeError.wrongPage
            case "timeout": throw BridgeError.timeout
            case "empty": throw BridgeError.empty
            case "invalid_page": throw BridgeError.invalid
            default: throw BridgeError.unavailable
            }
        }
        guard let page = envelope.page else { throw BridgeError.invalid }
        return try page.validated()
    }

    static func openCourse(timeout: TimeInterval = 1.5) throws -> String {
        let data = try request("openCourse", timeout: timeout)
        struct Envelope: Decodable { let ok: Bool; let action: String?; let error: String? }
        let envelope: Envelope
        do { envelope = try JSONDecoder().decode(Envelope.self, from: data) }
        catch { throw BridgeError.unavailable }
        guard envelope.ok, let action = envelope.action,
              ["activated", "navigated", "opened"].contains(action) else { throw BridgeError.unavailable }
        return action
    }
}

struct PageReadResult {
    let source: String
    let prompt: String
}

enum PageAccess {
    static func read() throws -> PageReadResult {
        var bridgeError: Error?
        if CourseBridge.isAvailable() {
            do {
                let page = try CourseBridge.readPage()
                return PageReadResult(
                    source: "World History page · extension · " + Date().formatted(date: .omitted, time: .standard),
                    prompt: page.prompt())
            } catch {
                bridgeError = error
            }
        }
        do {
            let text = try CoursePage.read()
            return PageReadResult(
                source: "World History excerpt · Chrome · " + Date().formatted(date: .omitted, time: .standard),
                prompt: text)
        } catch {
            if let pageError = error as? PageError, pageError == .permission { throw error }
            if let bridgeError {
                if let bridge = bridgeError as? BridgeError, bridge == .unavailable { throw error }
                throw bridgeError
            }
            throw error
        }
    }
}

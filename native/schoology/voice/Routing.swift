import Foundation

struct HistorySession {
    static let coursePath = "/course/1000000001"
    static let materials = URL(string: "https://example.schoology.com" + coursePath + "/materials")!
    enum Action: Equatable { case openHistory, stop }
    private(set) var opened = false
    private(set) var stopped = false
    private(set) var sources: [String] = []

    // Speech partials replace the whole utterance and can revise earlier words.
    mutating func update(_ transcript: String) -> Action? {
        guard !stopped else { return nil }
        let words = transcript.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "[^a-z0-9']+", with: " ", options: .regularExpression)
        func matches(_ pattern: String) -> Bool {
            words.range(of: pattern, options: .regularExpression) != nil
        }
        if matches(#"\b(stop listening|cancel that|never mind|nevermind|do not open|don'?t open)\b"#) {
            stopped = true
            return .stop
        }
        let route = matches(#"\b(world history|history (project|class|assignment|homework|course)|open history|history on schoology)\b"#)
            && !matches(#"\b(browser|search|browsing|american|us|art|music) history\b"#)
        if route { sources = Self.sourceNotes(transcript) }
        if route && !opened {
            opened = true
            return .openHistory
        }
        return nil
    }

    static func sourceNotes(_ transcript: String) -> [String] {
        let marker = try! NSRegularExpression(
            pattern: #"(?i)\b(?:(?:first|second|third|fourth|fifth|next) source|source (?:one|two|three|four|five|[1-5]))\b(?:\s+is\b)?|\bend sources\b"#)
        let string = transcript as NSString
        let markers = marker.matches(in: transcript, range: NSRange(location: 0, length: string.length))
        var notes: [String] = []
        for (index, match) in markers.enumerated() {
            if string.substring(with: match.range).lowercased() == "end sources" { break }
            let start = NSMaxRange(match.range)
            let end = index+1 < markers.count ? markers[index+1].range.location : string.length
            let note = string.substring(with: NSRange(location: start, length: end-start))
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:;.")))
            if !note.isEmpty { notes.append(note) }
        }
        return notes
    }
}

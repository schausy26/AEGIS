import Foundation

@main struct Tests {
    static func main() {
        let base = HistorySession.materials.absoluteString
        for suffix in ["", "/", "?folder=1", "#agenda"] {
            precondition(PageText.allowed(URL(string: base + suffix)!))
        }
        for url in ["https://example.schoology.com/course/1000000001",
                    "https://example.schoology.com/course/1000000001/",
                    "https://example.schoology.com/course/1000000001/assignments",
                    "https://example.schoology.com/course/1000000001/agenda?week=1"] {
            precondition(PageText.allowed(URL(string: url)!))
        }
        for url in [base + "/other", base + "%2Fother", base.replacingOccurrences(of: "https", with: "http"),
                    base.replacingOccurrences(of: "1000000001", with: "123"),
                    base.replacingOccurrences(of: "1000000001", with: "10000000010"),
                    base.replacingOccurrences(of: ".com/", with: ".com.example.com/"),
                    base.replacingOccurrences(of: ".com/", with: ".com:1234/"),
                    base.replacingOccurrences(of: "//", with: "//name:pw@"),
                    "https://example.schoology.com/course/1000000001%2Fother",
                    "https://example.schoology.com/login", "file:///tmp/test"] {
            precondition(!PageText.allowed(URL(string: url)!))
        }
        var page = PageText()
        let screen = CGRect(x: 0, y: 0, width: 300, height: 200)
        page.add("hidden", frame: screen.offsetBy(dx: 400, dy: 0), viewport: screen)
        page.add("   Weekly\n agenda ", frame: screen, viewport: screen)
        page.add("Weekly agenda", frame: screen, viewport: screen)
        precondition(page.text == "Weekly agenda")
        for i in 0...100 {
            page.add(String(i) + String(repeating: "a", count: 450), frame: screen, viewport: screen)
        }
        precondition(page.full && page.text.count <= 2400)
        print("PASS — course URL, offscreen filtering, normalization and bounds")
        var session = HistorySession()
        let cue = "Hey, so we have that one history project"
        precondition(session.update("Hey, so we have that one history") == nil)
        precondition(session.update(cue) == .openHistory)
        precondition(session.update(cue + " first source is a letter") == nil)
        precondition(session.sources == ["a letter"])
        precondition(session.update(cue + " first source is a book, source 2: a speech. End sources. Help me.") == nil)
        precondition(session.sources == ["a book", "a speech"])
        precondition(session.update("cancel that") == .stop)
        precondition(session.update(cue) == nil)
        for text in ["browser history", "open browser history", "art history project", "history of music", "schoology", "open a website"] {
            var other = HistorySession()
            precondition(other.update(text) == nil)
        }
        for text in ["don't open world history", "never mind that history project", "stop listening"] {
            var other = HistorySession()
            precondition(other.update(text) == .stop)
        }
        var next = HistorySession()
        precondition(next.update("Hey Aegis, open World History.") == .openHistory)
        precondition(HistorySession.materials.host == "example.schoology.com")
        print("PASS — partial routing, corrections, notes, cancellation, exclusions and reset")

        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = Int(fixed.timeIntervalSince1970 * 1000)
        let samplePage = CoursePageData(
            url: HistorySession.materials.absoluteString, title: "World History", course: "World History",
            scannedAt: stamp, assignments: [CourseAssignment(title: "Essay", deadline: "Friday",
                url: "https://example.schoology.com/assignment/123")],
            deadlines: [CourseDeadline(text: "Due Friday", title: "Essay",
                url: "https://example.schoology.com/assignment/123")],
            folders: [CourseFolder(name: "Unit 4",
                url: "https://example.schoology.com/course/1000000001/materials?folder=7")],
            agenda: [CourseAgendaEntry(day: "MONDAY", type: "DEADLINE", description: "Essay due")],
            sources: [CourseSource(text: "Source packet", url: "https://example.org/source")],
            text: "Weekly agenda")
        precondition((try? samplePage.validated(now: fixed)) != nil)
        let brief = samplePage.prompt()
        precondition(brief.contains("Assignments detected: 1"))
        precondition(brief.contains("Weekly agenda entries: 1"))
        precondition(brief.contains("Source links: 1"))
        let blank = CoursePageData(
            url: HistorySession.materials.absoluteString, title: "", course: "World History",
            scannedAt: stamp, assignments: [], deadlines: [], folders: [], agenda: [], sources: [],
            text: "Course page")
        precondition(blank.prompt().contains("- none detected on the visible page"))
        let otherCourse = CoursePageData(
            url: "https://example.schoology.com/course/123/materials", title: "", course: "World History",
            scannedAt: stamp, assignments: [], deadlines: [], folders: [], agenda: [], sources: [],
            text: "Course page")
        precondition((try? otherCourse.validated(now: fixed)) == nil)
        let stale = CoursePageData(
            url: HistorySession.materials.absoluteString, title: "", course: "World History",
            scannedAt: stamp - 400000, assignments: [], deadlines: [], folders: [], agenda: [], sources: [],
            text: "Course page")
        precondition((try? stale.validated(now: fixed)) == nil)
        let badSource = CoursePageData(
            url: HistorySession.materials.absoluteString, title: "", course: "World History",
            scannedAt: stamp, assignments: [], deadlines: [], folders: [], agenda: [],
            sources: [CourseSource(text: "Bad", url: "javascript:alert(1)")], text: "Course page")
        precondition((try? badSource.validated(now: fixed)) == nil)
        print("PASS — structured page URL, freshness, link and empty-section validation")
    }
}

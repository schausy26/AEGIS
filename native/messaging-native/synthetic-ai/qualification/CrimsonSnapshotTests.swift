import Darwin
import Foundation

// Offline self-test for the Phase 4.0A provider and deployment boundaries.
// It creates only temporary files owned by the current account, reads no
// portal, Messages database, credential or network and sends nothing.
// Run: qualification/crimson-snapshot-tests.sh

enum CrimsonSnapshotTestError: Error {
    case failed(String)
}

enum CrimsonSnapshotTests {
    static let folder = "aegis-crimson-snapshot-tests"
    static let clock = "2026-12-08T15:01:00.000Z"

    static func check(_ condition: Bool, _ name: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(name)\n".utf8))
            exit(1)
        }
        print("PASS: \(name)")
    }

    static func expect(_ error: CrimsonSnapshotError, _ name: String,
                       _ body: () throws -> Void) {
        do {
            try body()
            check(false, name + " (no error)")
        } catch let thrown as CrimsonSnapshotError {
            check(thrown == error, name + " (\(thrown))")
        } catch {
            check(false, name + " (unexpected error)")
        }
    }

    static func document(rows: String = """
        [{"title":"Math Help","teacher":"Grace Example","room":"F12","availability":"OPEN","spotsRemaining":7}]
        """, observedAt: String = "2026-12-08T15:00:00.000Z") -> String {
        """
        {"version":1,"state":"DASHBOARD","observedAt":"\(observedAt)","dashboard":{"dateLabel":"Tue Dec 8","sessions":\(rows)}}
        """
    }

    static func makeFile(_ directory: URL, _ name: String, _ contents: String,
                         mode: mode_t = 0o644) throws -> URL {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8)) else {
            throw CrimsonSnapshotTestError.failed("write \(name)")
        }
        guard chmod(url.path, mode) == 0 else {
            throw CrimsonSnapshotTestError.failed("chmod \(name)")
        }
        return url
    }

    static func makeDirectory(_ parent: URL, _ name: String,
                              mode: mode_t = 0o755) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: NSNumber(value: mode)])
        guard chmod(url.path, mode) == 0 else {
            throw CrimsonSnapshotTestError.failed("chmod dir")
        }
        return url
    }

    static func repositoryRoot() -> URL {
        var candidate = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while candidate.path != "/" {
            if FileManager.default.fileExists(
                atPath: candidate.appendingPathComponent("native/crimson-hour/bridge.mjs").path) {
                return candidate
            }
            candidate = candidate.deletingLastPathComponent()
        }
        return candidate
    }

    static func runSnapshotReaderChecks(_ root: URL) throws {
        let directory = try makeDirectory(root, "snapshot")
        let policy = CrimsonSnapshotPolicy(path: directory.appendingPathComponent("snapshot.json").path)
        expect(.unavailable, "missing snapshot fails closed") {
            _ = try CrimsonSnapshotReader.document(policy)
        }
        let file = try makeFile(directory, "snapshot.json", document())
        let loaded = try CrimsonSnapshotReader.document(policy)
        check(loaded["version"] as? Int == 1, "valid snapshot parses as a JSON object")

        try FileManager.default.removeItem(at: file)
        let link = directory.appendingPathComponent("snapshot.json")
        let target = try makeFile(directory, "target.json", document())
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        expect(.unavailable, "symlinked snapshot is refused") {
            _ = try CrimsonSnapshotReader.document(policy)
        }
        try FileManager.default.removeItem(at: link)

        _ = try makeFile(directory, "snapshot.json", document(), mode: 0o666)
        expect(.unsafePermissions, "world-writable snapshot is refused") {
            _ = try CrimsonSnapshotReader.document(policy)
        }
        _ = try makeFile(directory, "snapshot.json", document(), mode: 0o664)
        expect(.unsafePermissions, "group-writable snapshot is refused") {
            _ = try CrimsonSnapshotReader.document(policy)
        }
        _ = try makeFile(directory, "snapshot.json", document(), mode: 0o644)
        let wrongOwner = CrimsonSnapshotPolicy(path: policy.path, owner: 0)
        expect(.unsafeOwner, "wrong snapshot owner is refused") {
            _ = try CrimsonSnapshotReader.document(wrongOwner)
        }

        _ = try makeFile(directory, "snapshot.json", "", mode: 0o644)
        expect(.emptyFile, "empty snapshot is refused") {
            _ = try CrimsonSnapshotReader.document(policy)
        }
        let oversized = String(repeating: " ", count: CrimsonSnapshotPolicy.defaultMaxBytes + 1)
        _ = try makeFile(directory, "snapshot.json", oversized, mode: 0o644)
        expect(.tooLarge, "oversized snapshot is refused") {
            _ = try CrimsonSnapshotReader.document(policy)
        }

        _ = try makeFile(directory, "snapshot.json", "{not json", mode: 0o644)
        expect(.malformedDocument, "malformed snapshot is refused") {
            _ = try CrimsonSnapshotReader.document(policy)
        }
        _ = try makeFile(directory, "snapshot.json", "[]", mode: 0o644)
        expect(.malformedDocument, "non-object snapshot is refused") {
            _ = try CrimsonSnapshotReader.document(policy)
        }

        // A directory that another account can write would allow a swap.
        _ = try makeFile(directory, "snapshot.json", document(), mode: 0o644)
        try FileManager.default.removeItem(at: directory)
        let writable = try makeDirectory(root, "snapshot-writable", mode: 0o777)
        let writablePolicy = CrimsonSnapshotPolicy(
            path: try makeFile(writable, "snapshot.json", document()).path)
        expect(.unsafeDirectory, "world-writable snapshot directory is refused") {
            _ = try CrimsonSnapshotReader.document(writablePolicy)
        }

        // Rename a different file over the path during the read.
        let replaceDirectory = try makeDirectory(root, "snapshot-replace")
        let replaced = try makeFile(replaceDirectory, "snapshot.json", document())
        let replacement = try makeFile(replaceDirectory, "replacement.json", document())
        let replacePolicy = CrimsonSnapshotPolicy(path: replaced.path)
        let replacementPath = replacement.path
        expect(.changedDuringRead, "snapshot replaced during a read is refused") {
            _ = try CrimsonSnapshotReader.read(replacePolicy) {
                _ = rename(replacementPath, replaced.path)
            }
        }
    }

    static func runRefreshChecks(_ root: URL) throws {
        let dir = try makeDirectory(root, "refresh", mode: 0o700)
        let now = Date()
        let format = ISO8601DateFormatter.service
        let stamp = format.string(from: now)
        let due = format.string(from: now.addingTimeInterval(60))
        let valid = """
        {"version":1,"status":"CURRENT","lastAttemptAt":"\(stamp)","lastSuccessAt":"\(stamp)","lastObservedAt":"\(stamp)","failureCount\":0,"nextDueAt":"\(due)"}
        """
        func status(_ file: URL, _ seconds: Double = 2) -> String {
            CrimsonRefreshReader.read(path: file.path, now: now.addingTimeInterval(seconds)).status
        }
        let file = try makeFile(dir, "status", valid, mode: 0o600)
        check(status(file) == "current" && status(file, 72) == "stale", "refresh expires on missed heartbeat")
        let failed = valid.replacingOccurrences(of: "Count\":0", with: "Count\":1")
        let retry = try makeFile(dir, "retry", failed, mode: 0o600)
        check(status(retry) == "unavailable", "failed capture overrides current last good")
        let wide = try makeFile(dir, "wide", valid, mode: 0o644)
        check(status(wide) == "none", "private refresh mode required")
        for (i, bad) in [valid.replacingOccurrences(of: "{", with: "{\"extra\":1,"),
                         String(repeating: "x", count: 4097), valid.replacingOccurrences(of: stamp, with: due),
                         valid.replacingOccurrences(of: "CURRENT", with: "UNKNOWN")].enumerated() {
            let invalid = try makeFile(dir, "bad-\(i)", bad, mode: 0o600)
            check(status(invalid) == "none", "bad refresh rejected \(i)")
        }
    }

    static func runFeatureChecks() throws {
        let on = [CrimsonSnapshotFeature.enableVariable: "1"]
        let off: [String: String] = [:]
        check(!CrimsonSnapshotFeature.isEnabled(environment: off, killSwitch: "/none",
                                                probe: { _ in false }),
              "snapshot provider is off by default")
        check(CrimsonSnapshotFeature.isEnabled(environment: on, killSwitch: "/none",
                                               probe: { _ in false }),
              "exact flag enables the snapshot provider")
        check(!CrimsonSnapshotFeature.isEnabled(environment: [CrimsonSnapshotFeature.enableVariable: "true"],
                                                killSwitch: "/none", probe: { _ in false }),
              "only the exact value 1 enables the provider")
        check(!CrimsonSnapshotFeature.isEnabled(environment: on, killSwitch: "/kill",
                                                probe: { _ in true }),
              "kill switch beats the enable flag")
        check(!CrimsonSnapshotFeature.isEnabled(environment: on, killSwitch: "/kill",
                                                probe: { _ in nil }),
              "unknown kill-switch state fails closed")
        check(!CrimsonSnapshotFeature.isEnabled(environment: off, killSwitch: "/kill",
                                                probe: { _ in true }),
              "kill switch with the flag off stays disabled")

        let policy = CrimsonSnapshotPolicy(path: "/tmp/snapshot.json")
        check(CrimsonProvider.source(environment: off, policy: policy,
                                     killSwitch: "/none", probe: { _ in false }) == .simulated,
              "resolved provider is the fixture provider when disabled")
        check(CrimsonProvider.source(environment: on, policy: policy,
                                     killSwitch: "/none", probe: { _ in false }) == .snapshot(policy),
              "resolved provider is the snapshot provider when enabled")
        check(CrimsonLookupSource.snapshot(policy).replyMode == .snapshot &&
              CrimsonLookupSource.simulated.replyMode == .simulated,
              "each provider selects its own reply wording")
    }

    static func runResourceChecks(_ repository: URL, scratch: URL) throws {
        let modules = repository.appendingPathComponent("native/crimson-hour", isDirectory: true)
        let node = try CrimsonRuntimeResources.vettedNode()
        check(node.path == CrimsonRuntimeResources.nodeExecutable,
              "installed Node is root-owned and protected")
        check(!CrimsonRuntimeResources.sha256(Data()).isEmpty, "sha256 helper works")

        // The review pins must match the tracked modules.
        for file in CrimsonBridgePins.files {
            let path = modules.appendingPathComponent(file.name)
            guard let data = FileManager.default.contents(atPath: path.path) else {
                check(false, "missing module \(file.name)")
                return
            }
            check(CrimsonRuntimeResources.sha256(data) == file.sha256,
                  "reviewed pin matches \(file.name)")
        }

        let staged = try CrimsonRuntimeResources.stageModules(from: modules)
        defer { CrimsonRuntimeResources.removeStaged(staged) }
        var info = stat()
        check(lstat(staged.path, &info) == 0 && info.st_mode & 0o7777 == 0o700,
              "staged modules live in a private directory")
        for name in CrimsonBridgePins.names {
            let path = staged.appendingPathComponent(name).path
            var fileInfo = stat()
            check(lstat(path, &fileInfo) == 0 && fileInfo.st_mode & 0o7777 == 0o600,
                  "staged module \(name) is owner-only")
        }

        // A tampered module copy must fail the pin before it can run.
        let tamperedDirectory = try makeDirectory(scratch, "modules-tampered", mode: 0o755)
        for name in CrimsonBridgePins.names {
            let source = modules.appendingPathComponent(name)
            let data = try Data(contentsOf: source)
            _ = try makeFile(tamperedDirectory, name, String(decoding: data, as: UTF8.self))
        }
        let target = tamperedDirectory.appendingPathComponent("bridge.mjs")
        let handle = try FileHandle(forWritingTo: target)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        do {
            _ = try CrimsonRuntimeResources.stageModules(from: tamperedDirectory)
            check(false, "tampered module is refused")
        } catch CrimsonResourceError.moduleIntegrityFailure {
            check(true, "tampered module is refused")
        }

        // A location without the pinned modules must fail closed.
        do {
            _ = try CrimsonRuntimeResources.stageModules(from: scratch)
            check(false, "missing modules fail closed")
        } catch {
            check(true, "missing modules fail closed")
        }
    }

    /// A fresh capture uses the current Chicago date so the trusted freshness
    /// window accepts it. The observation time is always the capture time.
    static func freshDocument(observedAt moment: Date = Date())
        -> (text: String, date: String, observedAt: String) {
        let now = moment
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? TimeZone(identifier: "UTC")!
        let label = DateFormatter()
        label.calendar = calendar
        label.locale = Locale(identifier: "en_US_POSIX")
        label.timeZone = calendar.timeZone
        label.dateFormat = "EEE MMM d"
        let day = DateFormatter()
        day.calendar = calendar
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = calendar.timeZone
        day.dateFormat = "yyyy-MM-dd"
        let observed = CrimsonSnapshotClock.iso8601(now)
        let text = """
            {"version":1,"state":"DASHBOARD","observedAt":"\(observed)","dashboard":{"dateLabel":"\(label.string(from: now))","sessions":[{"title":"Math Help","teacher":"Grace Example","room":"F12","availability":"OPEN","spotsRemaining":7}]}}
            """
        return (text, day.string(from: now), observed)
    }

    static func runProviderChecks(_ root: URL) throws {
        let directory = try makeDirectory(root, "provider")
        let fresh = freshDocument()
        let path = try makeFile(directory, "snapshot.json", fresh.text).path
        let policy = CrimsonSnapshotPolicy(path: path)
        let budget = SyntheticInferenceBudget(callerDeadline: DispatchTime.now() + .seconds(30))
        let query = CrimsonQuery(date: fresh.date)
        let result = try CrimsonLookup.perform(query, budget: budget, source: .snapshot(policy))
        check(result.kind == "RESULT" && result.total == 1,
              "snapshot provider returns the validated row")
        check(result.observedAt == fresh.observedAt,
              "snapshot provider keeps the file observation time")
        let reply = CrimsonLookup.formatReply(query: query, result: result, mode: .snapshot)
        check(reply.hasPrefix("CRIMSON snapshot"), "snapshot wording never claims a live fetch")
        check(reply.utf8.count <= SyntheticConversationContext.replyBytes,
              "snapshot reply stays inside the 96-byte bound")
        let simulated = CrimsonLookup.formatReply(query: query, result: result, mode: .simulated)
        check(simulated.hasPrefix("sim CRIMSON"), "simulated wording is unchanged")

        // A stale file stays a distinct state and never returns rows.
        let staleDocument = freshDocument(observedAt: Date().addingTimeInterval(-360))
        let stalePath = try makeFile(directory, "stale.json", staleDocument.text).path
        let stale = try CrimsonLookup.perform(CrimsonQuery(date: staleDocument.date),
            budget: budget, source: .snapshot(CrimsonSnapshotPolicy(path: stalePath)))
        check(stale.kind == "STALE" && stale.sessions.isEmpty,
              "stale snapshot returns the stale state without rows")

        // Unreadable, oversized or malformed files fail as unavailable.
        let bad = try makeFile(directory, "bad.json", "{").path
        do {
            _ = try CrimsonLookup.perform(query, budget: budget,
                source: .snapshot(CrimsonSnapshotPolicy(path: bad)))
            check(false, "malformed snapshot fails closed")
        } catch {
            check(true, "malformed snapshot fails closed")
        }
        let missing = CrimsonSnapshotPolicy(path: directory.appendingPathComponent("none.json").path)
        do {
            _ = try CrimsonLookup.perform(query, budget: budget, source: .snapshot(missing))
            check(false, "missing snapshot fails the lookup")
        } catch {
            check(true, "missing snapshot fails the lookup")
        }

        // The snapshot clock is always the listener clock, not file content.
        let forged = String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
            .replacingOccurrences(of: fresh.observedAt, with: "2099-01-01T00:00:00.000Z")
        let forgedPath = try makeFile(directory, "forged.json", forged).path
        let future = try CrimsonLookup.perform(query, budget: budget,
            source: .snapshot(CrimsonSnapshotPolicy(path: forgedPath)))
        check(future.kind == "INVALID_DATA" && future.sessions.isEmpty,
              "future-dated snapshot fails closed")

        // Phase 5: dated unavailable states expire, and a legacy undated state
        // uses the checked file modification time so it still expires.
        let unavailablePath = try makeFile(directory, "unavailable.json",
            "{\"version\":1,\"state\":\"PROVIDER_UNAVAILABLE\"}").path
        let unavailable = try CrimsonLookup.perform(query, budget: budget,
            source: .snapshot(CrimsonSnapshotPolicy(path: unavailablePath)))
        check(unavailable.kind == "PROVIDER_UNAVAILABLE" && unavailable.observedAt != nil,
              "fresh legacy undated state uses file time and remains available")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-360)],
            ofItemAtPath: unavailablePath)
        let expiredLegacy = try CrimsonLookup.perform(query, budget: budget,
            source: .snapshot(CrimsonSnapshotPolicy(path: unavailablePath)))
        check(expiredLegacy.kind == "STALE" && expiredLegacy.displayedDate == nil &&
              expiredLegacy.sessions.isEmpty && expiredLegacy.observedAt != nil,
              "stale legacy undated state expires automatically")
        let staleReply = CrimsonLookup.formatReply(query: query, result: expiredLegacy, mode: .snapshot)
        check(staleReply.contains("stale provider state") &&
              SyntheticConversationContext.validReply(staleReply),
              "expired provider state reply is truthful and bounded")
        let oldObserved = CrimsonSnapshotClock.iso8601(Date().addingTimeInterval(-360))
        let datedPath = try makeFile(directory, "dated-unavailable.json",
            "{\"version\":1,\"state\":\"PROVIDER_UNAVAILABLE\",\"observedAt\":\"\(oldObserved)\"}").path
        let datedExpired = try CrimsonLookup.perform(query, budget: budget,
            source: .snapshot(CrimsonSnapshotPolicy(path: datedPath)))
        check(datedExpired.kind == "STALE" && datedExpired.observedAt == oldObserved,
              "dated unavailable state expires with its observation time")
    }

    static func runResponderChecks() throws {
        let budget = SyntheticInferenceBudget(callerDeadline: DispatchTime.now() + .seconds(30))
        var performs = 0
        let responder = CrimsonResponder(source: .snapshot(CrimsonSnapshotPolicy(path: "/none")),
            perform: { _, _ in
                performs += 1
                return CrimsonResult(kind: "NO_SESSIONS", displayedDate: "2026-12-08",
                    observedAt: "2026-12-08T15:00:00.000Z", sessions: [], total: 0,
                    page: 1, totalPages: 0)
            })

        for prompt in ["hello there", "how are you", "the second one", "never mind",
                       "cancel that", "sign me up", "what is the weather"] {
            let decision = responder.route(prompt, history: [], budget: budget)
            if case .notCrimson = decision {
                continue
            }
            check(false, "unrelated or out-of-context message must not trigger a lookup: \(prompt)")
        }
        check(performs == 0, "unrelated and out-of-context messages never reach the provider")

        let lookup = responder.route("Who has crimson hour on 2026-12-08?", history: [],
                                     budget: budget)
        guard case .reply(let reply) = lookup else {
            check(false, "a Crimson lookup reaches the provider")
            return
        }
        check(performs == 1, "one Crimson lookup reaches the provider once")
        check(reply.hasPrefix("CRIMSON snapshot"), "responder uses snapshot wording")

        // A structured command is answered in the same truthful wording.
        let structured = responder.route("CRIMSON 2026-12-08", history: [], budget: budget)
        if case .reply(let text) = structured {
            check(text.hasPrefix("CRIMSON snapshot"), "structured command uses snapshot wording")
        } else {
            check(false, "structured command replies")
        }
    }

    static func runBundledChecks(_ repository: URL, scratch: URL) throws {
        // Build a minimal app bundle with the reviewed modules and a launcher
        // copy of this binary, then run it from "/" so no repository path can
        // satisfy the lookup.
        let app = try makeDirectory(scratch, "Probe.app")
        let contents = try makeDirectory(app, "Contents")
        let macos = try makeDirectory(contents, "MacOS")
        let resources = try makeDirectory(contents, "Resources")
        let modules = try makeDirectory(resources, "crimson-hour")
        let source = repository.appendingPathComponent("native/crimson-hour")
        for name in CrimsonBridgePins.names {
            let data = try Data(contentsOf: source.appendingPathComponent(name))
            guard FileManager.default.createFile(atPath: modules.appendingPathComponent(name).path,
                                                 contents: data) else {
                throw CrimsonSnapshotTestError.failed("bundle module \(name)")
            }
        }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let launcher = macos.appendingPathComponent("probe")
        guard FileManager.default.createFile(atPath: launcher.path,
                                             contents: try Data(contentsOf: executable),
                                             attributes: [.posixPermissions: NSNumber(value: 0o755)]) else {
            throw CrimsonSnapshotTestError.failed("bundle launcher")
        }
        let process = Process()
        process.executableURL = launcher
        process.arguments = ["--bundle-probe", modules.path]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        check(process.terminationStatus == 0 && text.contains("BUNDLE_PROBE=PASS"),
              "bundled app resolves its own resources outside the repository")
    }

    static func bundleProbe(_ expected: String) throws {
        let directory = try CrimsonRuntimeResources.moduleDirectory()
        guard directory.path == expected else {
            throw CrimsonSnapshotTestError.failed("bundle path \(directory.path)")
        }
        let policy = CrimsonSnapshotPolicy(path: "/none")
        _ = policy
        print("BUNDLE_PROBE=PASS")
    }

    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 2 && arguments[0] == "--bundle-probe" {
            try bundleProbe(arguments[1])
            return
        }
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(folder + "-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? FileManager.default.removeItem(at: root) }

        try runRefreshChecks(root)
        try runFeatureChecks()
        try runSnapshotReaderChecks(root)
        let repository = repositoryRoot()
        try runResourceChecks(repository, scratch: root)
        try runProviderChecks(root)
        try runResponderChecks()
        try runBundledChecks(repository, scratch: root)
        try ServiceCoreTests.run()
        print("phase40a stage=self_test result=PASS")
    }
}

@main
enum CrimsonSnapshotTestMain {
    static func main() {
        do {
            try CrimsonSnapshotTests.main()
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }
}

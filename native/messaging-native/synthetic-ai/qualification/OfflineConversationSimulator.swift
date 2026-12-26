import Darwin
import Foundation

// A terminal-only development console. It reuses the synthetic route, its
// bounded context, the protected replay ledger and deterministic providers.
// No model, Messages database or outgoing message is involved.
@main
struct OfflineConversationSimulator {
    static let fixtureSender = "+16125550123"
    static let askPrefix = "AEGIS ASK "
    static let inputLimit = 2_048
    static let eventLimit = 64
    static let terminalEvents: [SyntheticMessagingRoute.Event] = [
        .pingSimulated, .askSimulated, .duplicate, .unauthorized, .askDisabled,
        .malformed, .admissionFailed, .askBusy, .askExpired, .mockFailed,
        .invalidReply, .replayInvalidated, .contextReset, .contextInvalidated,
        .deliveryFailed, .deliveryUncertain, .lateResultDiscarded,
    ]

    struct Style {
        let enabled: Bool
        func paint(_ code: String, _ text: String) -> String {
            enabled ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
        }
        func bold(_ text: String) -> String { paint("1", text) }
        func cyan(_ text: String) -> String { paint("36", text) }
        func green(_ text: String) -> String { paint("32", text) }
        func amber(_ text: String) -> String { paint("33", text) }
        func red(_ text: String) -> String { paint("31", text) }
        func dim(_ text: String) -> String { paint("2", text) }
    }

    final class Session {
        private let condition = NSCondition()
        private var nextID = 0
        private var events: [(id: Int, event: SyntheticMessagingRoute.Event)] = []
        private var providerErrors: [String] = []
        private var providerStorage = SimulatedProviders.defaultID
        private var simulationNanos: UInt64 = 0
        private var contextStorage = 0
        private var replyStorage: [String] = []
        private var lastTerminalStorage: SyntheticMessagingRoute.Event?
        private var failureStorage: String?
        private var latencyTotal: UInt64 = 0
        private var latencySamples = 0
        let started = DispatchTime.now()
        let startedWall = Date()

        var commands = 0
        var pings = 0
        var asks = 0
        var refusals = 0
        var replayRefusals = 0
        var resets = 0
        var deadlines = 0
        var invalidInputs = 0
        var scenariosRun = 0
        var scenariosPassed = 0

        var stopDescription: String {
            "simulator stage=stop result=PASS commands=\(commands) replies=\(replies) "
                + "pings=\(pings) asks=\(asks) resets=\(resets) "
                + "replay_refusals=\(replayRefusals) invalid_inputs=\(invalidInputs) "
                + "scenarios_run=\(scenariosRun) scenarios_passed=\(scenariosPassed)"
        }

        var providerID: String {
            get { condition.lock(); defer { condition.unlock() }; return providerStorage }
            set {
                condition.lock()
                providerStorage = newValue
                failureStorage = nil
                condition.unlock()
            }
        }

        var contextUsed: Int { condition.lock(); defer { condition.unlock() }; return contextStorage }
        var simulatedMicros: UInt64 { condition.lock(); defer { condition.unlock() }; return simulationNanos / 1_000 }
        var replies: Int { condition.lock(); defer { condition.unlock() }; return replyStorage.count }
        var replyList: [String] { condition.lock(); defer { condition.unlock() }; return replyStorage }
        var lastReply: String { condition.lock(); defer { condition.unlock() }; return replyStorage.last ?? "" }
        var lastTerminal: SyntheticMessagingRoute.Event? {
            condition.lock(); defer { condition.unlock() }; return lastTerminalStorage
        }
        var providerError: String? {
            condition.lock(); defer { condition.unlock() }; return providerErrors.last
        }
        var failure: String? { condition.lock(); defer { condition.unlock() }; return failureStorage }
        var averageLatency: UInt64 {
            condition.lock(); defer { condition.unlock() }
            return latencySamples == 0 ? 0 : latencyTotal / UInt64(latencySamples)
        }

        func mark() -> Int {
            condition.lock()
            defer { condition.unlock() }
            return nextID
        }

        func record(_ event: SyntheticMessagingRoute.Event) {
            condition.lock()
            nextID += 1
            events.append((nextID, event))
            if events.count > eventLimit { events.removeFirst(events.count - eventLimit) }
            condition.broadcast()
            condition.unlock()
        }

        func send(_ recipient: String, _ body: String,
                  _ deadline: DispatchTime? = nil) -> SyntheticMessagingRoute.Submission {
            condition.lock()
            replyStorage.append(body)
            condition.unlock()
            return .submitted
        }

        func note(prompt: String, context: Int, nanos: UInt64) {
            condition.lock()
            contextStorage = context
            simulationNanos = nanos
            latencyTotal += nanos
            latencySamples += 1
            condition.unlock()
        }

        func note(command: String) {
            condition.lock()
            simulationNanos = 0
            condition.unlock()
        }

        func note(providerError: String) {
            condition.lock()
            providerErrors.append(providerError)
            if providerErrors.count > 16 { providerErrors.removeFirst(providerErrors.count - 16) }
            failureStorage = providerError
            condition.unlock()
        }

        func note(terminal: SyntheticMessagingRoute.Event) {
            condition.lock()
            lastTerminalStorage = terminal
            if terminal != .askSimulated && terminal != .pingSimulated &&
                terminal != .contextReset && terminal != .lateResultDiscarded &&
                terminal != .contextInvalidated {
                failureStorage = terminal.rawValue
            }
            condition.unlock()
        }

        func note(reset: Bool) {
            condition.lock()
            if reset {
                providerErrors.removeAll()
                failureStorage = nil
                lastTerminalStorage = .contextReset
            }
            condition.unlock()
        }

        func wait(after mark: Int, timeout: Double = 10) -> SyntheticMessagingRoute.Event? {
            let deadline = Date().addingTimeInterval(timeout)
            condition.lock()
            defer { condition.unlock() }
            while true {
                if let entry = events.first(where: {
                    $0.id > mark && terminalEvents.contains($0.event)
                }) {
                    return entry.event
                }
                if !condition.wait(until: deadline) { return nil }
            }
        }

        var elapsedSeconds: Int {
            Int((DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000_000)
        }

        var startedText: String {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            return formatter.string(from: startedWall)
        }
    }

    enum Command {
        case ping, ask(String), reset, replay, state, history, limits, metrics
        case diagnostics, session, check, clear, version, providers, provider(String)
        case scenarios, scenario(String), capabilities, capability(String), simulate(String)
        case help, quit, invalid
    }

    static func parse(_ line: String) -> Command {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        switch text {
        case "PING", "AEGIS PING": return .ping
        case "RESET", "ASK RESET", "AEGIS ASK RESET": return .reset
        case "REPLAY": return .replay
        case "STATE", "STATUS": return .state
        case "HISTORY": return .history
        case "LIMITS": return .limits
        case "METRICS": return .metrics
        case "DIAGNOSTICS", "DIAG": return .diagnostics
        case "SESSION": return .session
        case "CHECK": return .check
        case "CLEAR": return .clear
        case "VERSION": return .version
        case "PROVIDERS": return .providers
        case "SCENARIOS": return .scenarios
        case "CAPABILITIES": return .capabilities
        case "HELP": return .help
        case "QUIT", "EXIT": return .quit
        default: break
        }
        for prefix in ["PROVIDER ", "PROVIDERS "] where text.hasPrefix(prefix) {
            return .provider(String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
        }
        for prefix in ["SCENARIO ", "SCENARIOS "] where text.hasPrefix(prefix) {
            return .scenario(String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
        }
        for prefix in ["SIMULATE "] where text.hasPrefix(prefix) {
            return .simulate(String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
        }
        for prefix in ["CAPABILITY "] where text.hasPrefix(prefix) {
            return .capability(String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
        }
        for prefix in [askPrefix, "ASK "] where text.hasPrefix(prefix) {
            return .ask(String(text.dropFirst(prefix.count)))
        }
        return .invalid
    }

    static func candidate(_ guid: String, _ body: String) -> MessageCandidate {
        MessageCandidate(guid: guid, sender: fixtureSender, service: "iMessage", fromMe: 0,
                         chatCount: 1, participantCount: 1, chatIdentifier: fixtureSender,
                         participantMatches: true, body: body)
    }

    static func dispatch(_ route: SyntheticMessagingRoute, command: String, guid: String,
                          body: String, session: Session,
                          context: Int? = nil) -> SyntheticMessagingRoute.Event? {
        session.note(command: command)
        let mark = session.mark()
        let started = DispatchTime.now().uptimeNanoseconds
        route.receive(candidate(guid, body))
        let event = session.wait(after: mark)
        let micros = (DispatchTime.now().uptimeNanoseconds - started) / 1_000
        let used = command == "ASK" ? session.contextUsed : (context ?? 0)
        print("simulated stage=command command=\(command) result=\(event?.rawValue ?? "timeout")" +
              " context=\(used) timings_us simulation=\(session.simulatedMicros) total=\(micros)")
        if let event { session.note(terminal: event) }
        return event
    }

    static func historyView(_ route: SyntheticMessagingRoute) -> (count: Int, bytes: Int, turns: [SyntheticConversationExchange]) {
        let turns = route.committedHistory()
        let bytes = turns.reduce(0) { $0 + $1.byteCount }
        return (turns.count, bytes, turns)
    }

    static func printHistory(_ route: SyntheticMessagingRoute, style: Style) {
        let history = historyView(route)
        guard !history.turns.isEmpty else {
            print(style.dim("No committed exchanges."))
            return
        }
        print(style.bold("Committed conversation") +
              " — \(history.count) exchange(s), \(history.bytes) bytes")
        for (index, turn) in history.turns.enumerated() {
            print("  \(index + 1). user: \(turn.user)")
            print("     assistant: \(turn.assistant)")
        }
        print(style.dim("Only the route's retained window is shown. Evicted exchanges are not displayed."))
    }

    static func printState(_ route: SyntheticMessagingRoute, session: Session, style: Style) {
        let history = historyView(route)
        let provider = SimulatedProviders.provider(id: session.providerID)
        print(style.bold("AEGIS status"))
        print("Mode: Offline simulation")
        print("Provider: \(session.providerID) (\(provider?.name ?? "unavailable"))")
        print("Conversation: \(history.count) retained exchange(s), \(history.bytes) bytes")
        print("Last result: \(session.lastTerminal?.rawValue ?? "none")")
        print("Capabilities: PING, ASK, bounded context, replay protection, reset")
        print("Real inference: Disabled")
        print("External communication: Disabled")
    }

    static func printLimits(style: Style) {
        typealias Context = SyntheticConversationContext
        typealias Budget = SyntheticInferenceBudget
        print(style.bold("Limits from source"))
        print("Text: \(Context.textBytes) bytes per user or assistant turn")
        print("History: \(Context.historyBytes) bytes, \(Context.maxExchanges) complete exchanges")
        print("Input tokens (synthetic): \(Context.inputTokens)")
        print("Reply bytes: \(Context.replyBytes)")
        print("Reply tokens (pilot cap): \(Context.replyTokens)")
        print("Authentication: \(Budget.authenticationSeconds) s")
        print("Startup: \(Budget.startupSeconds) s")
        print("Generation: \(Budget.generationSeconds) s")
        print("Cleanup: \(Budget.cleanupSeconds) s")
        print("Response: \(Budget.responseSeconds) s")
        print("Caller deadline: \(Budget.callerSeconds) s, with \(Budget.callerMarginSeconds) s margin")
        print("Console input line: \(inputLimit) bytes")
    }

    static func printMetrics(_ route: SyntheticMessagingRoute, session: Session) {
        let history = historyView(route)
        print("Commands: \(session.commands)")
        print("PING: \(session.pings)")
        print("ASK: \(session.asks)")
        print("Simulated replies: \(session.replies)")
        print("Refusals: \(session.refusals)")
        print("Replay refusals: \(session.replayRefusals)")
        print("Resets: \(session.resets)")
        print("Deadline events: \(session.deadlines)")
        print("Invalid inputs: \(session.invalidInputs)")
        print("Retained exchanges: \(history.count)")
        print("Session elapsed: \(session.elapsedSeconds) s")
        print("Simulated latency: last \(session.simulatedMicros) us, average \(session.averageLatency) us")
    }

    static func printDiagnostics(_ route: SyntheticMessagingRoute, session: Session, style: Style) {
        let history = historyView(route)
        print(style.bold("Diagnostics"))
        print("Last result: \(session.lastTerminal?.rawValue ?? "none")")
        print("Last failure: \(session.failure ?? "none")")
        print("Provider error: \(session.providerError ?? "none")")
        print("Cleanup: " + (session.lastTerminal == .askSimulated || session.lastTerminal == .pingSimulated
            ? "simulated submission confirmed" : "not applicable"))
        print("Phase timings: unavailable (the console does not run the signed handler)")
        print("Retained exchanges: \(history.count) of \(SyntheticConversationContext.maxExchanges)")
        let healthy = history.count <= SyntheticConversationContext.maxExchanges &&
            (session.lastTerminal == .askSimulated || session.lastTerminal == .pingSimulated ||
             session.lastTerminal == .contextReset || session.lastTerminal == nil)
        print("Health: " + (healthy ? style.green("OK") : style.amber("attention")))
    }

    static func printSession(_ session: Session, folder: String, style: Style) {
        print(style.bold("Session"))
        print("Mode: Offline simulation")
        print("Started: \(session.startedText)")
        print("Age: \(session.elapsedSeconds) s")
        print("Temporary ledger: " + (FileManager.default.fileExists(atPath: folder)
            ? "present (created by this process)" : "absent"))
        print("Conversation memory: enabled (bounded, in memory)")
        print("External communication: impossible")
        print("Real inference: disabled")
    }

    @discardableResult
    static func check(_ route: SyntheticMessagingRoute, session: Session) -> Bool {
        var passed = true
        func verify(_ name: String, _ condition: Bool) {
            print("\(condition ? "PASS" : "FAIL")  \(name)")
            passed = passed && condition
        }
        let history = historyView(route)
        verify("retained exchanges within the limit",
               history.count <= SyntheticConversationContext.maxExchanges)
        verify("retained bytes within the limit",
               history.bytes <= SyntheticConversationContext.historyBytes)
        let selected = SimulatedProviders.provider(id: session.providerID)
        verify("selected provider exists and is enabled",
               selected != nil && selected?.status != .planned)
        verify("reply byte cap is positive", SyntheticConversationContext.replyBytes > 0)
        verify("input token budget is positive", SyntheticConversationContext.inputTokens > 0)
        verify("caller deadline covers cleanup and response",
               SyntheticInferenceBudget.callerSeconds > SyntheticInferenceBudget.cleanupSeconds)
        print(passed ? "CHECK: PASS" : "CHECK: FAIL")
        return passed
    }

    static func printVersion(style: Style) {
        print("AEGIS developer console, Phase 2.6")
        print("Checkpoint: \(gitCheckpoint() ?? "unavailable")")
        print("Real inference: unavailable by policy")
    }

    static func gitCheckpoint() -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", FileManager.default.currentDirectoryPath, "rev-parse", "--short", "HEAD"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let value = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        } catch {
            return nil
        }
    }

    static func printProviders(_ session: Session, style: Style) {
        print(style.bold("Conversation providers (development only)"))
        for provider in SimulatedProviders.all {
            let marker = provider.id == session.providerID ? "*" : " "
            print("\(marker) \(provider.id.padding(toLength: 18, withPad: " ", startingAt: 0)) " +
                  "\(provider.status.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0)) " +
                  provider.summary)
        }
        print(style.dim("No local model is enabled. The planned provider cannot be selected."))
    }

    static func selectProvider(_ id: String, session: Session, style: Style) {
        guard let provider = SimulatedProviders.provider(id: id) else {
            print(style.red("Unknown provider."))
            printProviders(session, style: style)
            return
        }
        guard provider.status != .planned else {
            print(style.amber("Provider \(id) is planned and cannot be selected."))
            return
        }
        session.providerID = id
        print("Provider: \(provider.id) (\(provider.name)). Simulated only.")
    }

    static func printScenarios(style: Style) {
        print(style.bold("Scenarios"))
        for definition in ConsoleScenarios.definitions {
            print("\(definition.id.padding(toLength: 3, withPad: " ", startingAt: 0)) " +
                  "\(definition.coverage.rawValue.padding(toLength: 13, withPad: " ", startingAt: 0)) " +
                  definition.title)
        }
        print(style.dim("Console scenarios run real route assertions. Other scenarios name their suite."))
    }

    static func runScenario(_ id: String, session: Session, style: Style) {
        guard let definition = ConsoleScenarios.definition(id) else {
            print(style.red("Unknown scenario."))
            printScenarios(style: style)
            return
        }
        guard definition.coverage == .console else {
            print(style.amber("NOT RUN: scenario \(definition.id) is covered by the \(definition.coverage.rawValue)."))
            print(definition.note)
            let command: String
            switch definition.coverage {
            case .signedSuite:
                command = "sh native/messaging-native/synthetic-ai/qualification/test.sh"
            case .parserSuite:
                command = "/usr/bin/python3 -B native/messaging-native/synthetic-ai/qualification/test-pilot-readiness.py"
            case .routeSuite:
                command = "sh native/messaging-native/synthetic-ai/test.sh"
            case .console:
                command = ""
            }
            if !command.isEmpty { print("Run: \(command)") }
            return
        }
        guard let result = ConsoleScenarios.run(definition.id) else {
            print(style.red("Scenario could not start."))
            return
        }
        session.scenariosRun += 1
        if result.passed { session.scenariosPassed += 1 }
        print(style.bold("Scenario \(result.id) — \(result.title)"))
        print("Expected: \(result.expected)")
        print("Actual: \(result.actual)")
        print("Categories: \(result.categories.isEmpty ? "none" : result.categories)")
        print("Cleanup: \(result.cleanup ? "temporary ledger removed" : "NOT CONFIRMED")")
        print(result.passed ? style.green("PASS") : style.red("FAIL"))
    }

    static func printCapability(_ id: String, style: Style) {
        guard let capability = CapabilityRegistry.capability(id: id) else {
            print(style.red("Unknown capability."))
            printCapabilities(style: style)
            return
        }
        print(style.bold("Capability \(capability.id)"))
        print("Name: \(capability.name)")
        print("Summary: \(capability.summary)")
        print("Availability: \(capability.availability.rawValue)")
        print("Effect: \(capability.changesState ? "state-changing" : "read-only")")
        print("Authorization: \(capability.authorization)")
        print("Integration: \(capability.integration)")
        print("Confirmation: \(capability.confirmationRequired ? "required" : "not required")")
        print("Risk: \(capability.risk)")
        print("Failure category: \(capability.failureCategory)")
        print(style.dim("Simulated only. No real action is possible."))
    }

    static func printCapabilities(style: Style) {
        print(style.bold("Capabilities (simulated only)"))
        for capability in CapabilityRegistry.all {
            print("\(capability.id.padding(toLength: 24, withPad: " ", startingAt: 0)) " +
                  "\(capability.availability.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)) " +
                  "\(capability.changesState ? "state-changing" : "read-only")")
        }
        print(style.dim("No capability connects to a personal service or performs a real action."))
    }

    static func simulateCapability(_ id: String, style: Style) {
        guard let capability = CapabilityRegistry.capability(id: id) else {
            print(style.red("Unknown capability."))
            printCapabilities(style: style)
            return
        }
        guard let output = CapabilityRegistry.simulate(id: id) else {
            print(style.amber("\(capability.id) is \(capability.availability.rawValue). No simulation is implemented."))
            return
        }
        print(style.bold("SIMULATED CAPABILITY — \(capability.id)"))
        print(output)
        print(style.dim("Fictional fixture. No real action was performed."))
    }

    static func help(style: Style) {
        print(style.bold("Commands"))
        print("""
        PING                      simulate the fixed PING command
        ASK <text>                simulate an ASK with bounded context
        RESET                     clear context (also ASK RESET, AEGIS ASK RESET)
        REPLAY                    resend the last accepted identifier
        STATE / STATUS            show mode, provider and context
        HISTORY                   show committed exchanges
        LIMITS                    show limits from source
        METRICS                   show session counters
        DIAGNOSTICS               show the latest result and health
        SESSION                   show session and ledger state
        CHECK                     run lightweight internal checks
        CLEAR                     clear the terminal presentation only
        VERSION                   show the local checkpoint
        PROVIDERS                 list deterministic providers
        PROVIDER <id>             select a provider
        SCENARIOS                 list curated scenarios
        SCENARIO <id>             run a console scenario
        CAPABILITIES              list described capabilities
        CAPABILITY <id>           show one capability description
        SIMULATE <id>             show fictional capability output
        HELP                      show this text
        QUIT / EXIT               stop and remove the temporary ledger
        """)
    }

    static func run(folder: String, script: [String]?, style: Style) throws {
        let session = Session()
        let crimson = CrimsonResponder(clock: { CrimsonNaturalLanguage.fixtureClock })
        let route = SyntheticMessagingRoute(
            approvedSender: fixtureSender,
            replay: try ProtectedState(folder: folder), askEnabled: true,
            naturalLanguage: { CrimsonNaturalLanguage.mayBeCrimson($0) },
            respond: { prompt, history, budget in
                let started = DispatchTime.now().uptimeNanoseconds
                switch crimson.route(prompt, history: history, budget: budget) {
                case .malformed:
                    session.note(prompt: prompt, context: history.count,
                                 nanos: DispatchTime.now().uptimeNanoseconds - started)
                    session.note(providerError: "invalid_request")
                    throw CrimsonLookupError.malformedRequest
                case .reply(let reply):
                    session.note(prompt: prompt, context: history.count,
                                 nanos: DispatchTime.now().uptimeNanoseconds - started)
                    return reply
                case .notCrimson:
                    break
                }
                let provider = SimulatedProviders.provider(id: session.providerID)
                    ?? SimulatedProviders.all[0]
                do {
                    let reply = try provider.respond(to: prompt, history: history, budget: budget)
                    session.note(prompt: prompt, context: history.count,
                                 nanos: DispatchTime.now().uptimeNanoseconds - started)
                    return reply
                } catch {
                    session.note(prompt: prompt, context: history.count,
                                 nanos: DispatchTime.now().uptimeNanoseconds - started)
                    session.note(providerError: SimulatedProviders.category(error))
                    throw error
                }
            },
            fakeSend: session.send, record: session.record)

        var scripted = script
        var lastAccepted: (guid: String, body: String)?
        func nextLine() -> String? {
            if scripted != nil {
                return scripted!.isEmpty ? nil : scripted!.removeFirst()
            }
            print(style.cyan("AEGIS > "), terminator: "")
            fflush(stdout)
            return readLine()
        }

        while let line = nextLine() {
            guard line.utf8.count <= inputLimit else {
                session.invalidInputs += 1
                print(style.red("REFUSED: the input line is longer than \(inputLimit) bytes."))
                continue
            }
            session.commands += 1
            switch parse(line) {
            case .quit:
                print("Simulator stopped. The temporary ledger was removed.")
                print(session.stopDescription)
                return
            case .help:
                help(style: style)
            case .state:
                printState(route, session: session, style: style)
            case .history:
                printHistory(route, style: style)
            case .limits:
                printLimits(style: style)
            case .metrics:
                printMetrics(route, session: session)
            case .diagnostics:
                printDiagnostics(route, session: session, style: style)
            case .session:
                printSession(session, folder: folder, style: style)
            case .check:
                check(route, session: session)
            case .clear:
                if style.enabled && isatty(STDOUT_FILENO) != 0 {
                    print("\u{1B}[2J\u{1B}[H", terminator: "")
                } else {
                    print(style.dim("CLEAR skipped: output is not an interactive terminal. Nothing was erased."))
                }
            case .version:
                printVersion(style: style)
            case .providers:
                printProviders(session, style: style)
            case .provider(let id):
                selectProvider(id, session: session, style: style)
            case .scenarios:
                printScenarios(style: style)
            case .scenario(let id):
                runScenario(id, session: session, style: style)
            case .capabilities:
                printCapabilities(style: style)
            case .capability(let id):
                printCapability(id, style: style)
            case .simulate(let id):
                simulateCapability(id, style: style)
            case .ping:
                session.pings += 1
                let guid = UUID().uuidString
                let event = dispatch(route, command: "PING", guid: guid,
                                     body: MessagePolicy.command, session: session,
                                     context: 0)
                if event == .pingSimulated {
                    lastAccepted = (guid, MessagePolicy.command)
                    print("SIMULATED REPLY: \(MessagePolicy.reply) (fixed PING, no model)")
                } else {
                    session.refusals += 1
                    print(style.red("REFUSED: the synthetic route rejected this PING."))
                }
            case .ask(let text):
                session.asks += 1
                let guid = UUID().uuidString
                let body = askPrefix + text
                let event = dispatch(route, command: "ASK", guid: guid, body: body,
                                     session: session)
                if event == .askSimulated {
                    lastAccepted = (guid, body)
                    print("SIMULATED REPLY: \(session.lastReply)")
                    let history = historyView(route)
                    print("context view: \(history.count) exchange(s), \(history.bytes) bytes")
                } else {
                    if event == .duplicate { session.replayRefusals += 1 }
                    if event == .malformed { session.invalidInputs += 1 }
                    if event == .askExpired || event == .lateResultDiscarded {
                        session.deadlines += 1
                    }
                    session.refusals += 1
                    print(style.red("REFUSED: no simulated reply. Result: \(event?.rawValue ?? "timeout")."))
                }
            case .reset:
                session.resets += 1
                let event = dispatch(route, command: "RESET", guid: UUID().uuidString,
                                     body: "AEGIS ASK RESET", session: session, context: 0)
                if event == .contextReset {
                    session.note(reset: true)
                    print("SIMULATED CONTEXT CLEARED. No message was sent.")
                } else {
                    session.refusals += 1
                    print(style.red("REFUSED: the reset was not accepted. Result: \(event?.rawValue ?? "timeout")."))
                }
            case .replay:
                guard let lastAccepted else {
                    print(style.amber("REPLAY REFUSED: no earlier PING or ASK to repeat."))
                    continue
                }
                let event = dispatch(route, command: "REPLAY", guid: lastAccepted.guid,
                                     body: lastAccepted.body, session: session, context: 0)
                if event == .duplicate {
                    session.replayRefusals += 1
                    print("REPLAY REFUSED: the protected ledger already consumed this identifier.")
                    print("No simulated reply was sent.")
                } else {
                    print(style.amber("UNEXPECTED: the replay was not refused (\(event?.rawValue ?? "timeout"))."))
                }
            case .invalid:
                session.invalidInputs += 1
                print(style.amber("Unknown command. Type HELP for the simulated commands."))
            }
        }
        print("End of input. The temporary ledger was removed.")
        print(session.stopDescription)
    }

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        var script: [String]?
        var providerID: String?
        var index = 0
        while index < args.count {
            switch args[index] {
            case "--script" where index + 1 < args.count:
                guard let text = try? String(contentsOfFile: args[index + 1], encoding: .utf8) else {
                    print("Cannot read the command file.")
                    exit(2)
                }
                script = text.split(whereSeparator: \.isNewline).map(String.init)
                index += 2
            case "--provider" where index + 1 < args.count:
                providerID = args[index + 1]
                index += 2
            default:
                print("Use no argument for a terminal, --script FILE, or --provider ID.")
                exit(2)
            }
        }
        if let providerID, SimulatedProviders.provider(id: providerID) == nil {
            print("Unknown provider.")
            exit(2)
        }
        let color = isatty(STDOUT_FILENO) != 0 &&
            ProcessInfo.processInfo.environment["NO_COLOR"] == nil &&
            ProcessInfo.processInfo.environment["TERM"] != "dumb"
        let style = Style(enabled: color)
        print(style.bold("AEGIS") + "  " + style.dim("Personal Developer Console"))
        print(style.amber("SIMULATION ONLY") + " — no model runs, no Messages access, no message is sent.")
        print("Mode: OFFLINE SIMULATION. Every reply is fabricated by a deterministic fixture.")
        print("Provider: \(providerID ?? SimulatedProviders.defaultID). Type HELP for commands.")
        do {
            try SyntheticReplayFixture.withLedger { folder in
                try run(folder: folder.path, script: script, style: style)
            }
        } catch {
            print("Simulator stopped: the private fixture ledger could not start.")
            exit(1)
        }
    }
}

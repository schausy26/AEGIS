"""Materialize the reviewed inference sources for the disposable build."""
import pathlib
import subprocess
import sys

REVISION = "550369c1ef8a9eb9019cc413fe94cc0efaecc74e"
root, output = map(pathlib.Path, sys.argv[1:])

def load(name):
    return subprocess.check_output(
        ["git", "-C", str(root), "show", f"{REVISION}:native/ai-ipc/{name}.swift"], text=True
    )

def write(name, source):
    (output / f"{name}.swift").write_text(source)

def replace(source, before, after):
    if source.count(before) != 1:
        raise ValueError("Reviewed source no longer matches the qualification transform")
    return source.replace(before, after, 1)

for name in (
    "AuthenticatedTransport", "PeerIdentity", "RequestCorrelation", "ChatProtocol",
    "LocalInference", "ConversationMemory", "VerifiedPeerProcess", "OwnedChild",
    "ReviewJobActivation", "InferenceLifecycleTests", "InferenceFailureTests",
):
    write(name, load(name))

runtime = replace(
    load("RuntimeAdmission"), 'static let prefix = "aegis-model-probe."',
    "static let prefix = QualificationScope.runtimePrefix",
)
runtime = replace(runtime, '/tmp/aegis-model-run-', r'/tmp/\(QualificationScope.lockPrefix)-')
write("RuntimeAdmission", runtime)
lifecycle = replace(load("InferenceLifecycleTests"), '/tmp/aegis-model-probe.', r'/tmp/\(QualificationScope.runtimePrefix)')
lifecycle = replace(lifecycle, '        var requestTimeoutPID: pid_t = 0', '''        var generationPID: pid_t = 0
        var requestWritten = false
        do {
            _ = try VerifiedLocalInference.generateText(
                prompt: "In one sentence, why is the sky blue?", requestTimeoutSeconds: 1,
                onLaunch: { generationPID = $0 }, onRequestWritten: { requestWritten = true }
            )
            fatalError("Slow fixture generation exceeded the deadline and succeeded")
        } catch TransportError.timeout {}
        precondition(requestWritten && generationPID > 0 && kill(generationPID, 0) == -1 && errno == ESRCH)
        print("PASS: in-flight generation deadline enforced; child reaped")

        var requestTimeoutPID: pid_t = 0''')
write("InferenceLifecycleTests", lifecycle)

guardian = replace(
    load("ModelGuardian"),
    '''        #else
        let executable = "/Applications/Ollama.app/Contents/Resources/llama-server"
        let arguments = [executable, "--model", "/Users/exampleuser/Projects/AEGIS/local-ai-evaluation/models/blobs/sha256-8ecb5d4ad6172c63f9cbf1a07a04e525985a8a11a6e516da02b674c4010de716",''',
    '''        #elseif AEGIS_QUALIFICATION_REAL
        try QualifiedRunner.verifyOnDisk()
        let executable = QualifiedRunner.path
        let arguments = [executable, "--model", QualifiedRunner.model,''',
)
guardian = replace(guardian, 'directory.hasPrefix("/tmp/aegis-model-probe.")',
                   r'directory.hasPrefix("/tmp/\(QualificationScope.runtimePrefix)")')
guardian = replace(guardian, '        var argv = arguments.map { strdup($0) } + [nil]\n'
                   '        defer { argv.forEach { free($0) } }\n'
                   '        guard argv.dropLast().allSatisfy({ $0 != nil }) else { throw GuardianError.invalid }\n'
                   '        execv(executable, &argv)', r'''        try QualificationScope.enterCleanWorkingDirectory(directory)
        var argv = arguments.map { strdup($0) } + [nil]
        let modelEnvironment = ["HOME=\(directory)", "PATH=/usr/bin:/bin"]
        var environment = modelEnvironment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            environment.forEach { free($0) }
        }
        guard argv.dropLast().allSatisfy({ $0 != nil }), environment.dropLast().allSatisfy({ $0 != nil })
        else { throw GuardianError.invalid }
        execve(executable, &argv, &environment)''')
write("ModelGuardian", guardian)

fixture = replace(
    load("SyntheticModelFixture"),
    r'{\"content\":\"AEGIS CONNECTED\"}',
    r'{\"content\":\"AEGIS CONNECTED\",\"timings\":{\"predicted_n\":8,\"predicted_ms\":400}}',
)
fixture = replace(fixture, '        usleep(1_200_000)', '''        let directory = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
        let working = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        guard working.resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path,
              try FileManager.default.contentsOfDirectory(atPath: ".").isEmpty,
              ProcessInfo.processInfo.environment["HOME"] == directory.path,
              ProcessInfo.processInfo.environment["PATH"] == "/usr/bin:/bin",
              getenv("GGML_BACKEND_PATH") == nil, getenv("LLAMA_ARG_HOST") == nil,
              getenv("AEGIS_FIXTURE_SENTINEL") == nil else { exit(1) }
        usleep(1_200_000)''')
# Exercise the pilot's separate tokenizer and token-array completion offline.
fixture = replace(fixture, '        } else {\n            if request.contains("sky blue")', r'''        } else if request.hasPrefix("POST /tokenize ") {
            let body = try jsonBody(request)
            guard let content = body["content"] as? String, content.hasSuffix("<|channel|>final<|message|>"),
                  body["parse_special"] as? Bool == true, body["add_special"] as? Bool == true
            else { throw TransportError.invalidFrame }
            // Synthetic worker only. An empty subdirectory makes the actual
            // guardian's final rmdir fail after it reaps us and removes the socket.
            if content.contains("empty-token-fixture-dual") {
                guard mkdir("cleanup-blocker", 0o700) == 0 else { throw TransportError.unsafePath }
            }
            // Synthetic answers for the scripted conversation simulation.
            // Match the final user turn so history cannot select an answer.
            let finalUser = content.components(separatedBy: "<|start|>user<|message|>").last ?? ""
            let tokens: String
            if content.contains("empty-token-fixture") {
                tokens = "[]"
            } else if finalUser.hasPrefix("long-reply-fixture") {
                tokens = "[12,34]"
            } else if finalUser.hasPrefix("timeout-fixture") {
                tokens = "[12,99]"
            } else if finalUser.hasPrefix("Recall the fixture phrase.") &&
                      content.contains("Remember fixture phrase cobalt") {
                tokens = "[12,90]"
            } else if finalUser.hasPrefix("Recall the fixture phrase.") {
                tokens = "[12,91]"
            } else {
                tokens = "[12,56]"
            }
            response = "200 OK\r\n\r\n{\"tokens\":\(tokens)}"
        } else if let tokens = try jsonBody(request)["prompt"] as? [Int] {
            guard request.hasPrefix("POST /completion "),
                  [[12,34], [12,56], [12,90], [12,91], [12,99]].contains(tokens)
            else { throw TransportError.invalidFrame }
            // Hold the response past the pilot's five-second generation
            // deadline so the handler measures a real timeout and cleanup.
            if tokens == [12,99] { sleep(6) }
            let text = tokens == [12,34] ? String(repeating: "é", count: 48) + "!" :
                tokens == [12,90] ? "cobalt" :
                tokens == [12,91] ? "No fixture phrase." : String(repeating: "é", count: 48)
            response = "200 OK\r\n\r\n{\"content\":\"\(text)\"}"
        } else {
            if request.contains("sky blue")''')
fixture = replace(fixture, '    static func readRequest(', r'''    static func jsonBody(_ request: String) throws -> [String: Any] {
        guard let start = request.range(of: "\r\n\r\n")?.upperBound,
              let body = try JSONSerialization.jsonObject(with: Data(request[start...].utf8)) as? [String: Any]
        else { throw TransportError.invalidFrame }
        return body
    }

    static func readRequest(''')
write("SyntheticModelFixture", fixture)

inference = replace(
    load("VerifiedLocalInference"), '"c7b085939ff43169b83da8b965a974a70787c51f"', "QualifiedRunner.cdhash"
)
inference = replace(inference, '/tmp/aegis-model-probe.XXXXXXXX', r'/tmp/\(RuntimeAdmission.prefix)XXXXXXXX')
inference = replace(inference, '        onRuntimeDirectory: ((String) -> Void)? = nil',
                    '''        onRuntimeDirectory: ((String) -> Void)? = nil,
        onTokenizing: (() -> Void)? = nil, onTokensReady: (() -> Void)? = nil,
        onCleanup: ((Error?) -> Void)? = nil, onCleanupFailure: ((Error) -> Void)? = nil''')
inference = replace(inference, '''        let prompt = try LocalInference.permittedSyntheticPrompt(ChatProtocol.validate(prompt))
        let formattedPrompt = try ModelPrompt.build(prompt: prompt, history: history)''', '''        let result = try runBatch(prompts: [prompt], history: history, cancellation: cancellation,
                                  startupTimeoutSeconds: startupTimeoutSeconds,
                                  requestTimeoutSeconds: requestTimeoutSeconds, until: deadline, measure: false,
                                  onLaunch: onLaunch, onRequestWritten: onRequestWritten,
                                  onAnswerValidated: onAnswerValidated, onGuardianLaunch: onGuardianLaunch,
                                  onRuntimeDirectory: onRuntimeDirectory, onTokenizing: onTokenizing,
                                  onTokensReady: onTokensReady, onCleanup: onCleanup,
                                  onCleanupFailure: onCleanupFailure)
        guard let answer = result.answers.first else { throw InferenceError.invalidResponse }
        return answer
    }

    static func qualify(until deadline: UInt64) throws -> QualificationMeasurements {
        // Only these fixed synthetic inputs reach the qualification runner.
        let prompts = [
            "Reply with exactly AEGIS CONNECTED",
            "In one sentence, why is the sky blue?",
            "In one sentence, why is the sky blue?",
        ]
        let result = try runBatch(prompts: prompts, history: [], cancellation: InferenceCancellation(),
                                  startupTimeoutSeconds: 90, requestTimeoutSeconds: 45,
                                  until: deadline, measure: true)
        guard let metrics = result.measurements, metrics.completions.count == prompts.count,
              result.answers.first == "AEGIS CONNECTED" else { throw InferenceError.invalidResponse }
        return metrics
    }

    private struct Batch {
        let answers: [String]
        let measurements: QualificationMeasurements?
    }

    private static func runBatch(
        prompts: [String], history: [ConversationTurn], cancellation: InferenceCancellation,
        startupTimeoutSeconds: UInt64, requestTimeoutSeconds: UInt64, until deadline: UInt64,
        measure: Bool, onLaunch: ((pid_t) -> Void)? = nil, onRequestWritten: (() -> Void)? = nil,
        onAnswerValidated: (() -> Void)? = nil, onGuardianLaunch: ((pid_t) -> Void)? = nil,
        onRuntimeDirectory: ((String) -> Void)? = nil,
        onTokenizing: (() -> Void)? = nil, onTokensReady: (() -> Void)? = nil,
        onCleanup: ((Error?) -> Void)? = nil, onCleanupFailure: ((Error) -> Void)? = nil
    ) throws -> Batch {
        let formatted = try prompts.map { prompt in
            try ModelPrompt.build(prompt: LocalInference.permittedSyntheticPrompt(ChatProtocol.validate(prompt)),
                                  history: history)
        }''')
inference = replace(inference, "func exchangeWithGuardian() throws -> String {", "func exchangeWithGuardian() throws -> Batch {")
inference = replace(inference, "            try child.start(executable: GuardianPin.path", '''            let launchStarted = DispatchTime.now().uptimeNanoseconds
            try child.start(executable: GuardianPin.path''')
inference = replace(inference, '''            let startupBy = min(workBy, AuthenticatedTransport.deadline(seconds: startupTimeoutSeconds))''',
                    '''            #if AEGIS_CONVERSATION_PILOT
            let startupBy = min(workBy, launchStarted + startupTimeoutSeconds * 1_000_000_000)
            #else
            let startupBy = min(workBy, AuthenticatedTransport.deadline(seconds: startupTimeoutSeconds))
            #endif''')
inference = replace(inference, '''            let body = try JSONSerialization.data(withJSONObject: ["prompt": formattedPrompt, "n_predict": 96, "temperature": 0, "cache_prompt": false])
            let probe''', r'''            let startupMs = QualificationMeasurements.elapsedMs(since: launchStarted)
            var samples = ModelSamples()
            if measure {
                try samples.record(pid: modelPID)
                print("phase23 stage=authenticated_model_ready pid=\(modelPID)")
                fflush(stdout)
            }
            let probe''')
inference = replace(inference, '''            let (status, payload) = try exchange(method: "POST", route: "/completion", body: body, timeout: requestTimeoutSeconds, token: key)
            guard status == 200, let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let content = object["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw TransportError.invalidFrame }
            let normalized = content.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return try ModelPrompt.safeText(normalized)''', '''            var answers = [String]()
            var completions = [CompletionMeasurement]()
            for prompt in formatted {
                #if AEGIS_CONVERSATION_PILOT
                let generationBy = min(workBy, AuthenticatedTransport.deadline(seconds: requestTimeoutSeconds))
                onTokenizing?()
                let tokenizerInput = try JSONSerialization.data(withJSONObject: [
                    "content": prompt, "add_special": true, "parse_special": true,
                ])
                let (tokenStatus, tokenPayload) = try exchange(method: "POST", route: "/tokenize",
                    body: tokenizerInput, timeout: requestTimeoutSeconds, token: key, until: generationBy)
                guard tokenStatus == 200 else { throw InferenceError.invalidResponse }
                guard let object = try JSONSerialization.jsonObject(with: tokenPayload) as? [String: Any],
                      let tokens = object["tokens"] as? [Int],
                      (1...SyntheticConversationContext.inputTokens).contains(tokens.count) else {
                    throw TransportError.invalidFrame
                }
                onTokensReady?()
                let completionPrompt: Any = tokens
                #else
                let generationBy = UInt64.max
                let completionPrompt: Any = prompt
                #endif
                let body = try JSONSerialization.data(withJSONObject: [
                    "prompt": completionPrompt, "n_predict": 96, "temperature": 0, "cache_prompt": false,
                ])
                let started = DispatchTime.now().uptimeNanoseconds
                let (status, payload) = try exchange(method: "POST", route: "/completion", body: body,
                                                     timeout: requestTimeoutSeconds, token: key, until: generationBy)
                guard status == 200, let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                      let content = object["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw TransportError.invalidFrame }
                let normalized = content.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                answers.append(try ModelPrompt.safeText(normalized))
                if measure {
                    completions.append(CompletionMeasurement(payload: payload,
                        latencyMs: QualificationMeasurements.elapsedMs(since: started)))
                    try samples.record(pid: modelPID)
                }
            }
            let measurements = measure ? QualificationMeasurements(
                startupMs: startupMs, peakPhysicalBytes: samples.peak,
                networkSamples: samples.count, completions: completions
            ) : nil
            return Batch(answers: answers, measurements: measurements)''')
inference = replace(inference, '''        let result = Result {
            let answer = try exchangeWithGuardian()
            onAnswerValidated?()
            return answer
        }
        do {
            try cleanup()
        } catch InferenceError.processFailed {
            if case .failure(let original) = result { throw original }
            throw InferenceError.processFailed
        } catch {
            // Returning this category retires the backend so launchd can
            // clean its group, including a child without an authenticated socket.
            throw InferenceError.recoveryRequired
        }''', '''        let result = Result {
            let answer = try exchangeWithGuardian()
            onAnswerValidated?()
            return answer
        }
        switch result {
        case .failure(let error): onCleanup?(error)
        case .success: onCleanup?(nil)
        }
        do {
            try cleanup()
        } catch {
            if case InferenceError.processFailed = error {
                onCleanupFailure?(InferenceError.processFailed)
                if case .failure(let original) = result { throw original }
                throw InferenceError.processFailed
            }
            onCleanupFailure?(InferenceError.recoveryRequired)
            throw InferenceError.recoveryRequired
        }''')
write("VerifiedLocalInference", inference)

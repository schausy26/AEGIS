import Darwin
import Foundation

// Phase 3.0 experimental local inference adapter.
// Disabled by default. It is not connected to the messaging route, the
// developer console providers or production AEGIS. Qualification code calls it
// only with synthetic fixtures. The only permitted destination is the fixed
// numeric loopback endpoint. Responses are untrusted data.

struct LocalInferenceConfiguration {
    static let endpointString = "http://127.0.0.1:10100/inference/v1/chat/completions"
    static let modelID = "hf:unsloth/Qwen3.5-4B-MTP-GGUF/Qwen3.5-4B-UD-Q4_K_XL.gguf"
    static let contextWindow = 8_192
    static let maxCompletionTokensLimit = 2_048
    static let defaultReasoningEffort = "none"
    static let maxRequestBytes = 16_384
    static let maxResponseBytes = 65_536
    static let maxContentBytes = 2_048
    static let maxPromptBytes = 6_144
    static let maxSchemaBytes = 8_192

    let endpoint: URL
    let model: String
    let maxCompletionTokens: Int
    let reasoningEffort: String
    let timeoutSeconds: TimeInterval

    init(endpoint: URL = URL(string: endpointString)!,
         model: String = LocalInferenceConfiguration.modelID,
         maxCompletionTokens: Int = 192,
         reasoningEffort: String = LocalInferenceConfiguration.defaultReasoningEffort,
         timeoutSeconds: TimeInterval = 5.0) {
        self.endpoint = endpoint
        self.model = model
        self.maxCompletionTokens = maxCompletionTokens
        self.reasoningEffort = reasoningEffort
        self.timeoutSeconds = timeoutSeconds
    }

    /// Only plain HTTP to the exact numeric loopback endpoint is permitted.
    /// Credentials, queries, fragments and other hosts are rejected.
    static func isAllowedEndpoint(_ url: URL) -> Bool {
        guard url.scheme == "http",
              url.host == "127.0.0.1",
              url.port == 10100,
              url.user == nil,
              url.password == nil,
              url.query == nil,
              url.fragment == nil,
              url.path == "/inference/v1/chat/completions" ||
                url.path == "/inference/v1/models" else {
            return false
        }
        return true
    }

    static func experimentalDefault() -> LocalInferenceConfiguration {
        LocalInferenceConfiguration()
    }
}

enum LocalInferenceError: Error, Equatable {
    case invalidConfiguration
    case nonLoopbackEndpoint
    case requestTooLarge
    case unavailable
    case timeout
    case cancelled
    case httpStatus(Int)
    case redirect
    case responseTooLarge
    case malformedResponse
    case unsupportedModel
    case wrongFinishReason
    case invalidSchema
    case invalidValue
    case ambiguous

    var category: String {
        switch self {
        case .invalidConfiguration: return "invalid_configuration"
        case .nonLoopbackEndpoint: return "non_loopback_endpoint"
        case .requestTooLarge: return "request_too_large"
        case .unavailable: return "unavailable"
        case .timeout: return "timeout"
        case .cancelled: return "cancelled"
        case .httpStatus(let code): return "http_\(code)"
        case .redirect: return "redirect_rejected"
        case .responseTooLarge: return "response_too_large"
        case .malformedResponse: return "malformed_response"
        case .unsupportedModel: return "unsupported_model"
        case .wrongFinishReason: return "wrong_finish_reason"
        case .invalidSchema: return "invalid_schema"
        case .invalidValue: return "invalid_value"
        case .ambiguous: return "ambiguous"
        }
    }
}

final class InferenceCancellation {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

struct StructuredInferenceRequest {
    let systemPrompt: String
    let userPrompt: String
    let schemaName: String
    let schema: Data
    let maxOutputTokens: Int
    let timeoutSeconds: TimeInterval
}

struct StructuredInferenceMetrics {
    let promptTokens: Int?
    let completionTokens: Int?
    let totalTokens: Int?
    let timeToFirstTokenMs: Double?
    let promptMs: Double?
    let predictedMs: Double?
    let predictedPerSecond: Double?
    let wallMilliseconds: Double
}

struct StructuredInferenceResult {
    let content: Data
    let metrics: StructuredInferenceMetrics
}

struct LoopbackHTTPResponse {
    let statusCode: Int
    let url: URL?
    let body: Data
}

protocol LocalInferenceTransport {
    func send(_ request: URLRequest, timeout: TimeInterval,
              cancellation: InferenceCancellation)
        -> Result<LoopbackHTTPResponse, LocalInferenceError>
}

protocol LocalInferenceProvider {
    var configuration: LocalInferenceConfiguration { get }
    func completeStructured(_ request: StructuredInferenceRequest,
                            cancellation: InferenceCancellation)
        -> Result<StructuredInferenceResult, LocalInferenceError>
}

/// One bounded loopback HTTP exchange. Redirects, proxies, cookies and caches
/// are disabled. Response bytes are capped while reading.
final class URLSessionLoopbackTransport: NSObject, LocalInferenceTransport, URLSessionDataDelegate {
    private let maxResponseBytes: Int
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var response: HTTPURLResponse?
    private var body = Data()
    private var failure: LocalInferenceError?
    private var session: URLSession?
    private var task: URLSessionDataTask?

    init(maxResponseBytes: Int = LocalInferenceConfiguration.maxResponseBytes) {
        self.maxResponseBytes = maxResponseBytes
    }

    func send(_ request: URLRequest, timeout: TimeInterval,
              cancellation: InferenceCancellation)
        -> Result<LoopbackHTTPResponse, LocalInferenceError> {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: request)
        lock.lock()
        self.session = session
        self.task = task
        response = nil
        body = Data()
        failure = nil
        lock.unlock()
        task.resume()

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if semaphore.wait(timeout: .now() + .milliseconds(20)) == .success { break }
            if cancellation.isCancelled {
                task.cancel()
                _ = semaphore.wait(timeout: .now() + .milliseconds(300))
                session.invalidateAndCancel()
                return .failure(.cancelled)
            }
            if Date() >= deadline {
                task.cancel()
                _ = semaphore.wait(timeout: .now() + .milliseconds(300))
                session.invalidateAndCancel()
                return .failure(.timeout)
            }
        }
        lock.lock()
        let resultFailure = failure
        let resultResponse = response
        let resultBody = body
        lock.unlock()
        session.finishTasksAndInvalidate()
        if let resultFailure { return .failure(resultFailure) }
        guard let resultResponse else { return .failure(.malformedResponse) }
        return .success(LoopbackHTTPResponse(statusCode: resultResponse.statusCode,
                                             url: resultResponse.url, body: resultBody))
    }

    private func note(_ error: LocalInferenceError) {
        lock.lock()
        if failure == nil { failure = error }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        note(.redirect)
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            note(.malformedResponse)
            completionHandler(.cancel)
            return
        }
        lock.lock()
        self.response = http
        lock.unlock()
        if http.expectedContentLength > Int64(maxResponseBytes) {
            note(.responseTooLarge)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if body.count + data.count > maxResponseBytes {
            if failure == nil { failure = .responseTooLarge }
            lock.unlock()
            dataTask.cancel()
            return
        }
        body.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        lock.lock()
        if failure == nil, let error {
            if let urlError = error as? URLError {
                switch urlError.code {
                case .timedOut: failure = .timeout
                case .cancelled: failure = .cancelled
                default: failure = .unavailable
                }
            } else {
                failure = .unavailable
            }
        }
        if failure == nil && response == nil { failure = .malformedResponse }
        lock.unlock()
        semaphore.signal()
    }
}

/// Magnitude's OpenAI-compatible loopback endpoint as the first experimental
/// provider. Schema validation and trust decisions stay in the caller.
final class MagnitudeLocalInferenceProvider: LocalInferenceProvider {
    let configuration: LocalInferenceConfiguration
    private let transport: LocalInferenceTransport

    init(configuration: LocalInferenceConfiguration = LocalInferenceConfiguration(),
         transport: LocalInferenceTransport = URLSessionLoopbackTransport()) {
        self.configuration = configuration
        self.transport = transport
    }

    func completeStructured(_ request: StructuredInferenceRequest,
                            cancellation: InferenceCancellation)
        -> Result<StructuredInferenceResult, LocalInferenceError> {
        guard LocalInferenceConfiguration.isAllowedEndpoint(configuration.endpoint),
              configuration.model == LocalInferenceConfiguration.modelID,
              (1...LocalInferenceConfiguration.maxCompletionTokensLimit)
                .contains(configuration.maxCompletionTokens),
              ["none", "high"].contains(configuration.reasoningEffort),
              configuration.timeoutSeconds > 0 else {
            if !LocalInferenceConfiguration.isAllowedEndpoint(configuration.endpoint) {
                return .failure(.nonLoopbackEndpoint)
            }
            if configuration.model != LocalInferenceConfiguration.modelID {
                return .failure(.unsupportedModel)
            }
            return .failure(.invalidConfiguration)
        }
        guard !cancellation.isCancelled else { return .failure(.cancelled) }
        guard (1...configuration.maxCompletionTokens).contains(request.maxOutputTokens),
              request.timeoutSeconds > 0,
              !request.systemPrompt.isEmpty,
              !request.userPrompt.isEmpty else {
            return .failure(.invalidConfiguration)
        }
        let promptBytes = request.systemPrompt.utf8.count + request.userPrompt.utf8.count
        guard promptBytes <= LocalInferenceConfiguration.maxPromptBytes else {
            return .failure(.requestTooLarge)
        }
        guard request.schema.count > 0,
              request.schema.count <= LocalInferenceConfiguration.maxSchemaBytes,
              let schemaObject = try? JSONSerialization.jsonObject(with: request.schema),
              schemaObject is [String: Any] else {
            return .failure(.invalidSchema)
        }

        let body: [String: Any] = [
            "model": configuration.model,
            "messages": [
                ["role": "system", "content": request.systemPrompt],
                ["role": "user", "content": request.userPrompt],
            ],
            "max_tokens": request.maxOutputTokens,
            "temperature": 0,
            "stream": false,
            "reasoning_effort": configuration.reasoningEffort,
            "response_format": [
                "type": "json_schema",
                "json_schema": [
                    "name": request.schemaName,
                    "strict": true,
                    "schema": schemaObject,
                ],
            ],
        ]
        let payload: Data
        do {
            payload = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        } catch {
            return .failure(.invalidConfiguration)
        }
        guard payload.count <= LocalInferenceConfiguration.maxRequestBytes else {
            return .failure(.requestTooLarge)
        }
        var urlRequest = URLRequest(url: configuration.endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = payload
        urlRequest.timeoutInterval = min(request.timeoutSeconds, configuration.timeoutSeconds)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.httpShouldHandleCookies = false

        let started = Date()
        let timeout = min(request.timeoutSeconds, configuration.timeoutSeconds)
        let response: LoopbackHTTPResponse
        switch transport.send(urlRequest, timeout: timeout, cancellation: cancellation) {
        case .failure(let error):
            return .failure(error)
        case .success(let value):
            response = value
        }
        let wallMs = Date().timeIntervalSince(started) * 1_000
        if let finalURL = response.url, finalURL != configuration.endpoint {
            return .failure(.redirect)
        }
        if (300...399).contains(response.statusCode) {
            return .failure(.redirect)
        }
        guard response.statusCode == 200 else {
            return .failure(.httpStatus(response.statusCode))
        }
        guard !response.body.isEmpty,
              response.body.count <= LocalInferenceConfiguration.maxResponseBytes else {
            return response.body.isEmpty ? .failure(.malformedResponse)
                : .failure(.responseTooLarge)
        }
        guard let envelope = (try? JSONSerialization.jsonObject(with: response.body))
                as? [String: Any] else {
            return .failure(.malformedResponse)
        }
        guard let model = envelope["model"] as? String else {
            return .failure(.malformedResponse)
        }
        guard model == configuration.model else { return .failure(.unsupportedModel) }
        guard let choices = envelope["choices"] as? [[String: Any]],
              choices.count == 1 else {
            return .failure(.malformedResponse)
        }
        let choice = choices[0]
        guard let finish = choice["finish_reason"] as? String else {
            return .failure(.malformedResponse)
        }
        guard finish == "stop" else { return .failure(.wrongFinishReason) }
        guard let message = choice["message"] as? [String: Any],
              message["role"] as? String == "assistant" else {
            return .failure(.malformedResponse)
        }
        if let toolCalls = message["tool_calls"], !(toolCalls is NSNull) {
            return .failure(.invalidSchema)
        }
        if let functionCall = message["function_call"], !(functionCall is NSNull) {
            return .failure(.invalidSchema)
        }
        guard let content = message["content"] as? String else {
            return .failure(.malformedResponse)
        }
        let contentData = Data(content.utf8)
        guard !contentData.isEmpty else { return .failure(.malformedResponse) }
        guard contentData.count <= LocalInferenceConfiguration.maxContentBytes else {
            return .failure(.responseTooLarge)
        }

        let usage = envelope["usage"] as? [String: Any]
        let timings = envelope["timings"] as? [String: Any]
        let metrics = StructuredInferenceMetrics(
            promptTokens: Self.integer(usage?["prompt_tokens"]),
            completionTokens: Self.integer(usage?["completion_tokens"]),
            totalTokens: Self.integer(usage?["total_tokens"]),
            timeToFirstTokenMs: Self.number(timings?["time_to_first_token_ms"]),
            promptMs: Self.number(timings?["prompt_ms"]),
            predictedMs: Self.number(timings?["predicted_ms"]),
            predictedPerSecond: Self.number(timings?["predicted_per_second"]),
            wallMilliseconds: wallMs)
        return .success(StructuredInferenceResult(content: contentData, metrics: metrics))
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.intValue
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }
}

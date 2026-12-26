import Foundation

enum BridgeCategory: String, CaseIterable, Equatable {
    case ok

    // Connection and authentication
    case unavailable
    case connectionClosed = "connection_closed"
    case wrongAccount = "wrong_account"
    case authenticationFailed = "authentication_failed"
    case staleHeartbeat = "stale_heartbeat"
    case deadlineExceeded = "deadline_exceeded"

    // Request and replay policy
    case invalidRequest = "invalid_request"
    case invalidResponse = "invalid_response"
    case expiredRequest = "expired_request"
    case replayRefused = "replay_refused"
    case overloaded

    // Approved operations and components
    case approvalRequired = "approval_required"
    case operationFailed = "operation_failed"
    case serviceUnavailable = "service_unavailable"
    case listenerUnavailable = "listener_unavailable"
    case signatureInvalid = "signature_invalid"
    case stateUnavailable = "state_unavailable"
    case notReady = "not_ready"
    case internalError = "internal_error"

    var title: String {
        switch self {
        case .ok: return "OK"
        case .unavailable: return "Agent unavailable"
        case .connectionClosed: return "Connection closed"
        case .wrongAccount: return "Wrong account"
        case .authenticationFailed: return "Authentication failed"
        case .staleHeartbeat: return "Stale heartbeat"
        case .deadlineExceeded: return "Deadline exceeded"
        case .invalidRequest: return "Malformed request"
        case .invalidResponse: return "Invalid response"
        case .expiredRequest: return "Request expired"
        case .replayRefused: return "Replay refused"
        case .overloaded: return "Agent busy"
        case .approvalRequired: return "Approval required"
        case .operationFailed: return "Operation failed"
        case .serviceUnavailable: return "Service unavailable"
        case .listenerUnavailable: return "Listener unavailable"
        case .signatureInvalid: return "Signature invalid"
        case .stateUnavailable: return "State store unavailable"
        case .notReady: return "Not ready"
        case .internalError: return "Internal error"
        }
    }

    var explanation: String {
        switch self {
        case .ok:
            return "The approved request completed."
        case .unavailable:
            return "The UID 502 agent is not listening. Open the signed bridge app in the AEGISaegis account."
        case .connectionClosed:
            return "The agent closed the connection without a reply. The peer identity, signature, or policy check may have refused it."
        case .wrongAccount:
            return "The kernel reported a different user ID or account name than this bridge requires. No request was accepted."
        case .authenticationFailed:
            return "The peer code signature does not match this signed build. The connection failed closed."
        case .staleHeartbeat:
            return "The last successful heartbeat is older than the freshness limit. Data is not current."
        case .deadlineExceeded:
            return "The request or response did not finish inside its deadline. No automatic retry is made."
        case .invalidRequest:
            return "The request did not match the bounded bridge protocol. The agent rejected it."
        case .invalidResponse:
            return "The reply did not match the bounded bridge protocol and was discarded."
        case .expiredRequest:
            return "The request timestamp is outside the short acceptance window."
        case .replayRefused:
            return "This request was already admitted. Duplicate execution is blocked."
        case .overloaded:
            return "The agent reached its connection worker limit. Try again shortly."
        case .approvalRequired:
            return "Live service controls are not enabled. Separate explicit approval is required."
        case .operationFailed:
            return "The mock service operation failed. Its state was left unchanged."
        case .serviceUnavailable:
            return "The approved service is not available in this mock or live configuration."
        case .listenerUnavailable:
            return "A verified listener check is unavailable. No health claim is made."
        case .signatureInvalid:
            return "An application signature or identifier did not pass verification."
        case .stateUnavailable:
            return "The private state store or replay ledger is unavailable. New operations fail closed."
        case .notReady:
            return "One or more bridge readiness checks failed."
        case .internalError:
            return "The bridge refused an unexpected internal condition."
        }
    }
}

enum ApprovedService: String, CaseIterable {
    case fixedPing = "fixed-ping"
    case conversationPilot = "conversation-pilot"

    var displayName: String {
        switch self {
        case .fixedPing: return "Fixed Ping Listener"
        case .conversationPilot: return "Conversation Pilot"
        }
    }

    var detail: String {
        switch self {
        case .fixedPing:
            return "Approved native messaging listener in the AEGISaegis account."
        case .conversationPilot:
            return "Opt-in research listener. No verified live listener probe is available."
        }
    }
}

enum ServiceAction: String, CaseIterable {
    case start
    case stop
    case restart

    var title: String {
        switch self {
        case .start: return "Start"
        case .stop: return "Stop"
        case .restart: return "Restart"
        }
    }

    var operation: BridgeOperation {
        switch self {
        case .start: return .serviceStart
        case .stop: return .serviceStop
        case .restart: return .serviceRestart
        }
    }
}

enum BridgeOperation: String, CaseIterable {
    case heartbeat
    case status
    case verifyIdentity = "verify_identity"
    case selfTest = "self_test"
    case verifySignatures = "verify_signatures"
    case inspectListeners = "inspect_listeners"
    case checkReadiness = "check_readiness"
    case diagnosticSummary = "diagnostic_summary"
    case serviceStart = "service_start"
    case serviceStop = "service_stop"
    case serviceRestart = "service_restart"

    var title: String {
        switch self {
        case .heartbeat: return "Heartbeat"
        case .status: return "Status"
        case .verifyIdentity: return "Verify account identity"
        case .selfTest: return "Bridge self-test"
        case .verifySignatures: return "Verify application signatures"
        case .inspectListeners: return "Inspect listeners"
        case .checkReadiness: return "Check readiness"
        case .diagnosticSummary: return "Sanitized diagnostic summary"
        case .serviceStart: return "Start service"
        case .serviceStop: return "Stop service"
        case .serviceRestart: return "Restart service"
        }
    }

    var detail: String {
        switch self {
        case .heartbeat:
            return "Confirm the authenticated agent and listener are reachable."
        case .status:
            return "Read uptime, presence, listener, service, and startup state."
        case .verifyIdentity:
            return "Confirm both operating-system identities and peer signature checks."
        case .selfTest:
            return "Run six bounded internal checks. No external suite runs."
        case .verifySignatures:
            return "Verify this bridge build and, when present, Fixed Ping."
        case .inspectListeners:
            return "Inspect the bridge socket and Fixed Ping listener lock."
        case .checkReadiness:
            return "Evaluate bridge readiness and list locked or prepared controls."
        case .diagnosticSummary:
            return "Return an allowlisted summary with no paths or raw errors."
        case .serviceStart:
            return "Typed start request for an approved service. Live controls stay locked."
        case .serviceStop:
            return "Typed stop request for an approved service. Live controls stay locked."
        case .serviceRestart:
            return "Typed restart request for an approved service. Live controls stay locked."
        }
    }

    var serviceAction: ServiceAction? {
        switch self {
        case .serviceStart: return .start
        case .serviceStop: return .stop
        case .serviceRestart: return .restart
        default: return nil
        }
    }

    var isDiagnostic: Bool {
        switch self {
        case .verifyIdentity, .selfTest, .verifySignatures, .inspectListeners,
             .checkReadiness, .diagnosticSummary:
            return true
        default:
            return false
        }
    }
}

enum BridgeProtocolError: Error {
    case invalidFrame
    case invalidRequest
    case invalidField
}

enum BridgeProtocol {
    static let requestMagic = "AEGIS-BRIDGE-REQUEST/1"
    static let responseMagic = "AEGIS-BRIDGE-RESPONSE/1"
    static let unknownRequestID = "00000000-0000-0000-0000-000000000000"
    static let maxFrameBytes = 2048
    static let maxFields = 24
    static let maxFieldKeyLength = 31
    static let maxFieldValueLength = 200

    static func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
    }

    static func newNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func validRequestID(_ value: String) -> Bool {
        guard value.utf8.count == 36, let uuid = UUID(uuidString: value) else { return false }
        return uuid.uuidString == value
    }

    static func validNonce(_ value: String) -> Bool {
        value.utf8.count == 64 &&
            value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validArgument(operation: BridgeOperation, argument: String) -> Bool {
        if operation.serviceAction != nil {
            return ApprovedService(rawValue: argument) != nil
        }
        return argument.isEmpty
    }

    static func validFieldKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first,
              first.value >= 97, first.value <= 122,
              key.unicodeScalars.count <= maxFieldKeyLength else { return false }
        return key.unicodeScalars.allSatisfy {
            ($0.value >= 97 && $0.value <= 122) ||
                ($0.value >= 48 && $0.value <= 57) || $0.value == 95
        }
    }

    static func validFieldValue(_ value: String) -> Bool {
        guard !value.isEmpty, value.unicodeScalars.count <= maxFieldValueLength else { return false }
        return value.unicodeScalars.allSatisfy {
            $0.value >= 32 && $0.value <= 126 && $0.value != 61
        }
    }

    static func validateFields(_ fields: [String: String]) throws {
        guard fields.count <= maxFields else { throw BridgeProtocolError.invalidField }
        for (key, value) in fields {
            guard validFieldKey(key), validFieldValue(value) else {
                throw BridgeProtocolError.invalidField
            }
        }
    }

    static func checkFrameSize(_ data: Data) throws {
        guard !data.isEmpty, data.count <= maxFrameBytes else {
            throw BridgeProtocolError.invalidFrame
        }
    }

    static func parseText(_ data: Data) throws -> [String] {
        try checkFrameSize(data)
        guard let text = String(data: data, encoding: .utf8),
              !text.isEmpty,
              !text.unicodeScalars.contains(where: { $0.value == 13 || $0.value == 0 }) else {
            throw BridgeProtocolError.invalidFrame
        }
        return text.components(separatedBy: "\n")
    }

    static func stripPrefix(_ prefix: String, from line: String) throws -> String {
        guard line.hasPrefix(prefix) else { throw BridgeProtocolError.invalidFrame }
        return String(line.dropFirst(prefix.count))
    }

    static func encodeFields(_ fields: [String: String]) throws -> [String] {
        try validateFields(fields)
        return fields.keys.sorted().map { key in "\(key)=\(fields[key] ?? "")" }
    }

    static func decodeFields(_ lines: ArraySlice<String>) throws -> [String: String] {
        guard lines.count <= maxFields else { throw BridgeProtocolError.invalidFrame }
        var fields: [String: String] = [:]
        for line in lines {
            guard let separator = line.firstIndex(of: "=") else {
                throw BridgeProtocolError.invalidFrame
            }
            let key = String(line[..<separator])
            let value = String(line[line.index(after: separator)...])
            guard validFieldKey(key), validFieldValue(value), fields[key] == nil else {
                throw BridgeProtocolError.invalidFrame
            }
            fields[key] = value
        }
        return fields
    }
}

struct BridgeRequest: Equatable {
    let requestID: String
    let nonce: String
    let issuedAtMs: Int64
    let operation: BridgeOperation
    let argument: String

    init(
        requestID: String = UUID().uuidString,
        nonce: String = BridgeProtocol.newNonce(),
        issuedAtMs: Int64 = BridgeProtocol.nowMs(),
        operation: BridgeOperation,
        argument: String = ""
    ) throws {
        guard BridgeProtocol.validRequestID(requestID),
              BridgeProtocol.validNonce(nonce),
              issuedAtMs > 0,
              BridgeProtocol.validArgument(operation: operation, argument: argument) else {
            throw BridgeProtocolError.invalidRequest
        }
        self.requestID = requestID
        self.nonce = nonce
        self.issuedAtMs = issuedAtMs
        self.operation = operation
        self.argument = argument
    }

    func isFresh(nowMs: Int64, maxAgeMs: Int64, futureSkewMs: Int64) -> Bool {
        let delta = nowMs.subtractingReportingOverflow(issuedAtMs)
        if delta.overflow {
            // A timestamp far beyond nowMs is a hostile/far-future request.
            return false
        }
        let age = delta.partialValue
        return age >= -futureSkewMs && age <= maxAgeMs
    }

    func encode() throws -> Data {
        let lines = [
            BridgeProtocol.requestMagic,
            "request_id=\(requestID)",
            "nonce=\(nonce)",
            "issued_ms=\(issuedAtMs)",
            "operation=\(operation.rawValue)",
            "argument=\(argument)",
        ]
        let data = Data(lines.joined(separator: "\n").utf8)
        try BridgeProtocol.checkFrameSize(data)
        return data
    }

    static func decode(_ data: Data) throws -> BridgeRequest {
        let lines = try BridgeProtocol.parseText(data)
        guard lines.count == 6, lines[0] == BridgeProtocol.requestMagic else {
            throw BridgeProtocolError.invalidFrame
        }
        let requestID = try BridgeProtocol.stripPrefix("request_id=", from: lines[1])
        let nonce = try BridgeProtocol.stripPrefix("nonce=", from: lines[2])
        let issuedText = try BridgeProtocol.stripPrefix("issued_ms=", from: lines[3])
        let operationText = try BridgeProtocol.stripPrefix("operation=", from: lines[4])
        let argument = try BridgeProtocol.stripPrefix("argument=", from: lines[5])
        guard let issuedAtMs = Int64(issuedText),
              issuedText.utf8.allSatisfy({ (48...57).contains($0) }),
              issuedAtMs > 0,
              let operation = BridgeOperation(rawValue: operationText) else {
            throw BridgeProtocolError.invalidFrame
        }
        do {
            return try BridgeRequest(
                requestID: requestID,
                nonce: nonce,
                issuedAtMs: issuedAtMs,
                operation: operation,
                argument: argument
            )
        } catch {
            throw BridgeProtocolError.invalidFrame
        }
    }
}

struct BridgeResponse: Equatable {
    let requestID: String
    let code: BridgeCategory
    let fields: [String: String]

    var ok: Bool { code == .ok }

    init(requestID: String, code: BridgeCategory, fields: [String: String] = [:]) {
        self.requestID = requestID
        self.code = code
        self.fields = fields
    }

    static func success(requestID: String, fields: [String: String] = [:]) -> BridgeResponse {
        BridgeResponse(requestID: requestID, code: .ok, fields: fields)
    }

    static func failure(
        requestID: String,
        code: BridgeCategory,
        fields: [String: String] = [:]
    ) -> BridgeResponse {
        BridgeResponse(requestID: requestID, code: code == .ok ? .internalError : code, fields: fields)
    }

    func encode() throws -> Data {
        guard BridgeProtocol.validRequestID(requestID) else {
            throw BridgeProtocolError.invalidFrame
        }
        let fieldLines = try BridgeProtocol.encodeFields(fields)
        var lines = [
            BridgeProtocol.responseMagic,
            "request_id=\(requestID)",
            "ok=\(ok ? "PASS" : "FAIL")",
            "code=\(code.rawValue)",
        ]
        lines.append(contentsOf: fieldLines)
        let data = Data(lines.joined(separator: "\n").utf8)
        try BridgeProtocol.checkFrameSize(data)
        return data
    }

    static func decode(_ data: Data) throws -> BridgeResponse {
        let lines = try BridgeProtocol.parseText(data)
        guard lines.count >= 4, lines[0] == BridgeProtocol.responseMagic else {
            throw BridgeProtocolError.invalidFrame
        }
        let requestID = try BridgeProtocol.stripPrefix("request_id=", from: lines[1])
        guard BridgeProtocol.validRequestID(requestID) else {
            throw BridgeProtocolError.invalidFrame
        }
        let okText = try BridgeProtocol.stripPrefix("ok=", from: lines[2])
        guard okText == "PASS" || okText == "FAIL" else {
            throw BridgeProtocolError.invalidFrame
        }
        let codeText = try BridgeProtocol.stripPrefix("code=", from: lines[3])
        guard let code = BridgeCategory(rawValue: codeText) else {
            throw BridgeProtocolError.invalidFrame
        }
        let ok = okText == "PASS"
        guard (ok && code == .ok) || (!ok && code != .ok) else {
            throw BridgeProtocolError.invalidFrame
        }
        let fields = try BridgeProtocol.decodeFields(lines.dropFirst(4))
        return BridgeResponse(requestID: requestID, code: code, fields: fields)
    }
}

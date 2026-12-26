import Foundation

/// A separate envelope leaves the existing v2 text protocol and transport unchanged.
enum ContextWire {
    static let requestPrefix = Data("AEGIS-CONTEXT/1\n".utf8)
    private static let replyPrefix = Data("AEGIS-CONTEXT-RESULT/1\n".utf8)
    private static let frameBytes = 2_048

    struct Request: Codable {
        let id: String
        let prompt: String
        let history: [SyntheticConversationExchange]
        let deadline: UInt64

        var budget: SyntheticInferenceBudget {
            SyntheticInferenceBudget(callerDeadline: DispatchTime(uptimeNanoseconds: deadline))
        }
    }

    struct Reply: Codable {
        let id: String
        let answer: String
        let cleanupConfirmed: Bool
    }

    static func encode(_ request: Request, now: DispatchTime = .now()) throws -> Data {
        try validate(request, now: now)
        return try encode(request, prefix: requestPrefix)
    }

    static func request(_ frame: Data, now: DispatchTime = .now()) throws -> Request {
        let value: Request = try decode(frame, prefix: requestPrefix)
        try validate(value, now: now)
        return value
    }

    static func encode(_ reply: Reply) throws -> Data {
        guard RequestCorrelation.valid(reply.id),
              SyntheticConversationContext.validReply(reply.answer)
        else { throw TransportError.invalidFrame }
        return try encode(reply, prefix: replyPrefix)
    }

    static func answer(_ frame: Data, matches id: String) throws -> String {
        let reply: Reply = try decode(frame, prefix: replyPrefix)
        guard RequestCorrelation.valid(id), reply.id == id, reply.cleanupConfirmed,
              SyntheticConversationContext.validReply(reply.answer)
        else { throw TransportError.invalidFrame }
        return reply.answer
    }

    private static func validate(_ request: Request, now: DispatchTime) throws {
        guard RequestCorrelation.valid(request.id),
              SyntheticConversationContext.validText(request.prompt),
              SyntheticConversationContext.fits(request.history, prompt: request.prompt),
              request.history.allSatisfy({
                  SyntheticConversationContext.validText($0.user) &&
                  SyntheticConversationContext.validReply($0.assistant)
              }) else { throw TransportError.invalidFrame }
        guard request.budget.callerDeadline <= now + .seconds(SyntheticInferenceBudget.callerSeconds),
              now < request.budget.startupDeadline(from: now)
        else { throw TransportError.timeout }
    }

    private static func encode<T: Encodable>(_ payload: T, prefix: Data) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let frame = prefix + (try encoder.encode(payload))
        guard frame.count <= frameBytes else { throw TransportError.invalidFrame }
        return frame
    }

    private static func decode<T: Decodable>(_ frame: Data, prefix: Data) throws -> T {
        guard frame.starts(with: prefix), frame.count <= frameBytes,
              let value = try? JSONDecoder().decode(T.self, from: frame.dropFirst(prefix.count))
        else { throw TransportError.invalidFrame }
        return value
    }
}

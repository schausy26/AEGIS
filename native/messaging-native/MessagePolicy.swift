import Foundation

struct MessageCandidate {
    let guid: String?
    let sender: String?
    let service: String?
    let fromMe: Int?
    let chatCount: Int?
    let participantCount: Int?
    let chatIdentifier: String?
    let participantMatches: Bool
    let body: String?
}

enum MessagePolicy {
    static let command = "AEGIS PING"
    static let reply = "AEGIS ONLINE"

    static func validSender(_ sender: String) -> Bool {
        let bytes = Array(sender.utf8)
        guard (8...16).contains(bytes.count),
              bytes[0] == 43,
              (49...57).contains(bytes[1]) else {
            return false
        }
        return bytes.dropFirst(2).allSatisfy {
            (48...57).contains($0)
        }
    }

    static func authorizedGUID(
        _ message: MessageCandidate,
        approvedSender: String
    ) -> String? {
        guard validSender(approvedSender),
              let guid = message.guid,
              (1...256).contains(guid.utf8.count),
              guid.utf8.allSatisfy({ (32...126).contains($0) }),
              let sender = message.sender,
              sender.utf8.elementsEqual(approvedSender.utf8),
              message.service == "iMessage",
              message.fromMe == 0,
              message.chatCount == 1,
              message.participantCount == 1,
              let chat = message.chatIdentifier,
              chat.utf8.elementsEqual(approvedSender.utf8),
              message.participantMatches
        else {
            return nil
        }

        return guid
    }

    static func accepts(
        _ message: MessageCandidate,
        approvedSender: String
    ) -> Bool {
        authorizedGUID(message, approvedSender: approvedSender) != nil &&
            message.body?.utf8.elementsEqual(command.utf8) == true
    }
}

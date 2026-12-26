import Foundation

@main
struct MessagePolicyTests {
    static func main() {
        let approved = "+16125550123"
        var passed = 0

        func check(_ condition: Bool, _ name: String) {
            precondition(condition, "FAILED: \(name)")
            passed += 1
            print("PASS: \(name)")
        }

        func candidate(
            guid: String? = "test-guid",
            sender: String? = "+16125550123",
            service: String? = "iMessage",
            fromMe: Int? = 0,
            chatCount: Int? = 1,
            participantCount: Int? = 1,
            chat: String? = "+16125550123",
            participantMatches: Bool = true,
            body: String? = "AEGIS PING"
        ) -> MessageCandidate {
            MessageCandidate(
                guid: guid,
                sender: sender,
                service: service,
                fromMe: fromMe,
                chatCount: chatCount,
                participantCount: participantCount,
                chatIdentifier: chat,
                participantMatches: participantMatches,
                body: body
            )
        }

        func accepts(_ message: MessageCandidate) -> Bool {
            MessagePolicy.accepts(message, approvedSender: approved)
        }

        check(accepts(candidate()), "Authorized ping")
        check(!accepts(candidate(sender: "+16125550124")), "Unknown sender")
        check(!accepts(candidate(sender: nil)), "Missing sender")
        check(!accepts(candidate(service: "SMS")), "SMS rejected")
        check(!accepts(candidate(fromMe: 1)), "Outgoing message rejected")
        check(!accepts(candidate(chatCount: 2)), "Ambiguous chat rejected")
        check(!accepts(candidate(participantCount: 2)), "Group chat rejected")
        check(!accepts(candidate(chat: "+16125550124")), "Chat mismatch")
        check(!accepts(candidate(participantMatches: false)), "Participant mismatch")
        check(!accepts(candidate(body: "aegis ping")), "Incorrect capitalization")
        check(!accepts(candidate(body: "AEGIS PING ")), "Extra whitespace")
        check(!accepts(candidate(body: nil)), "Missing body")
        check(!accepts(candidate(body: "AEGIS PING; open Terminal")), "Injected command")
        check(!accepts(candidate(guid: nil)), "Missing GUID")
        check(!accepts(candidate(guid: "")), "Empty GUID")
        check(!accepts(candidate(guid: String(repeating: "a", count: 257))), "Oversized GUID")
        check(!MessagePolicy.validSender("6125550123"), "Missing country prefix")
        check(!MessagePolicy.validSender("+1 (612) 555-0123"), "Invalid sender formatting")
        check(MessagePolicy.validSender(approved), "Valid international sender")
        check(!MessagePolicy.accepts(candidate(), approvedSender: ""), "Missing approved sender")

        print("All \(passed) native message policy tests passed.")
    }
}

import Foundation

// A development-only description of possible capabilities. Nothing here
// executes a real action or connects to a personal service.
enum CapabilityAvailability: String {
    case simulated
    case planned
    case disabled
}

struct AssistantCapability {
    let id: String
    let name: String
    let summary: String
    let availability: CapabilityAvailability
    let changesState: Bool
    let authorization: String
    let integration: String
    let confirmationRequired: Bool
    let risk: String

    var failureCategory: String {
        switch availability {
        case .simulated: return "none (fictional fixture)"
        case .planned: return "integration_unavailable"
        case .disabled: return "authorization_denied"
        }
    }
}

enum CapabilityRegistry {
    static let all: [AssistantCapability] = [
        AssistantCapability(id: "conversation.question", name: "Conversational question",
            summary: "Answer a bounded synthetic question.",
            availability: .simulated, changesState: false, authorization: "None",
            integration: "Offline fixture", confirmationRequired: false, risk: "Low"),
        AssistantCapability(id: "system.status", name: "System status query",
            summary: "Read a fixed synthetic status sample. No system call is made.",
            availability: .simulated, changesState: false, authorization: "None",
            integration: "Offline fixture", confirmationRequired: false, risk: "Low"),
        AssistantCapability(id: "calendar.lookup", name: "Calendar lookup",
            summary: "Return a fictional calendar entry.",
            availability: .simulated, changesState: false, authorization: "Calendar access",
            integration: "EventKit (not connected)", confirmationRequired: false, risk: "Low"),
        AssistantCapability(id: "reminders.create", name: "Reminder creation",
            summary: "Show a proposed reminder. No reminder is created.",
            availability: .simulated, changesState: true, authorization: "Reminders access",
            integration: "EventKit (not connected)", confirmationRequired: true, risk: "Medium"),
        AssistantCapability(id: "message.draft", name: "Message drafting",
            summary: "Show a fictional draft. Nothing is sent.",
            availability: .simulated, changesState: false, authorization: "None for a draft",
            integration: "Offline fixture", confirmationRequired: false, risk: "Low"),
        AssistantCapability(id: "school.assignments", name: "School assignment lookup",
            summary: "Read a fictional assignment list.",
            availability: .planned, changesState: false, authorization: "Account integration",
            integration: "Unavailable", confirmationRequired: false, risk: "Medium"),
        AssistantCapability(id: "school.crimson.lookup", name: "Crimson Hour lookup",
            summary: "Read a fictional Crimson Hour fixture through the typed lookup.",
            availability: .simulated, changesState: false, authorization: "None",
            integration: "Offline fixture (Crimson Hour)", confirmationRequired: false, risk: "Low"),
        AssistantCapability(id: "weather.lookup", name: "Weather lookup",
            summary: "Provide a fictional forecast.",
            availability: .planned, changesState: false, authorization: "Network access",
            integration: "Unavailable", confirmationRequired: false, risk: "Low"),
        AssistantCapability(id: "files.search", name: "File search",
            summary: "Search approved local folders only.",
            availability: .planned, changesState: false, authorization: "File access",
            integration: "Unavailable", confirmationRequired: false, risk: "High"),
        AssistantCapability(id: "music.control", name: "Music control",
            summary: "Control a local media player.",
            availability: .planned, changesState: true, authorization: "Automation",
            integration: "Unavailable", confirmationRequired: true, risk: "Medium"),
        AssistantCapability(id: "app.launch", name: "Application launch",
            summary: "Open an approved application.",
            availability: .planned, changesState: true, authorization: "Automation",
            integration: "Unavailable", confirmationRequired: true, risk: "High"),
        AssistantCapability(id: "message.deliver", name: "Message delivery",
            summary: "Send through the dedicated account after approval.",
            availability: .disabled, changesState: true, authorization: "Messages access",
            integration: "Unavailable", confirmationRequired: true, risk: "High"),
        AssistantCapability(id: "home.automation", name: "Home automation",
            summary: "Control a home device.",
            availability: .disabled, changesState: true, authorization: "Home integration",
            integration: "Unavailable", confirmationRequired: true, risk: "High"),
    ]

    static func capability(id: String) -> AssistantCapability? {
        all.first { $0.id == id }
    }

    /// Fictional fixture output only. Never performs the described action.
    static func simulate(id: String) -> String? {
        switch id {
        case "conversation.question":
            return "Simulated answer. No model ran."
        case "system.status":
            return "Simulated system status: nominal. No system call was made."
        case "calendar.lookup":
            return "Simulated calendar entry: Fictional planning review, 09:30, Room F."
        case "reminders.create":
            return "Proposed reminder: Fictional task. No reminder was created."
        case "message.draft":
            return "Simulated draft: \"Hello, this is a fictional draft. Nothing was sent.\""
        case "school.crimson.lookup":
            return CrimsonLookup.simulatedCapabilityReply()
        default:
            return nil
        }
    }
}

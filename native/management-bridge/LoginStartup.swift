import Foundation

enum LoginStartupError: Error {
    case invalidExecutablePath
    case encodingFailed
}

/// Prepared login-startup plan. This build never writes a LaunchAgent and never
/// calls launchctl. A future opt-in requires separate explicit approval.
struct LoginStartupPlan {
    static let label = "com.aegis.management-bridge.agent"

    let executablePath: String
    let agentIdentity: AccountIdentity

    var plistPath: String {
        agentIdentity.homeDirectory + "/Library/LaunchAgents/\(Self.label).plist"
    }

    var logPath: String {
        agentIdentity.homeDirectory + "/Library/Logs/AEGIS Management Bridge.log"
    }

    func propertyList() throws -> [String: Any] {
        guard executablePath.hasPrefix("/"),
              !executablePath.contains("\0"),
              !executablePath.contains("\n"),
              !executablePath.contains("\r") else {
            throw LoginStartupError.invalidExecutablePath
        }
        return [
            "Label": Self.label,
            "ProgramArguments": [executablePath, "--agent"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Background",
            "ThrottleInterval": 10,
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
        ]
    }

    func plistData() throws -> Data {
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: try propertyList(),
                format: .xml,
                options: 0
            )
        } catch let error as LoginStartupError {
            throw error
        } catch {
            throw LoginStartupError.encodingFailed
        }
    }
}

enum LoginStartup {
    static let registeredByThisBuild = false
    static let statusText = "Prepared, not registered"

    static func planForAgent(
        executablePath: String,
        agentIdentity: AccountIdentity = BridgeAccountPolicy.agent
    ) throws -> LoginStartupPlan {
        let plan = LoginStartupPlan(
            executablePath: executablePath,
            agentIdentity: agentIdentity
        )
        _ = try plan.propertyList()
        return plan
    }
}

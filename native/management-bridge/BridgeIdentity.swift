import Darwin
import Foundation
import Security

struct AccountIdentity: Equatable {
    let uid: uid_t
    let accountName: String
    let homeDirectory: String
}

enum BridgeRole: String {
    case manager
    case agent

    var title: String {
        switch self {
        case .manager: return "Manager"
        case .agent: return "Agent"
        }
    }
}

enum BridgeAccountPolicy {
    static let manager = AccountIdentity(
        uid: 501,
        accountName: "exampleuser",
        homeDirectory: "/Users/exampleuser"
    )
    static let agent = AccountIdentity(
        uid: 502,
        accountName: "AEGISaegis",
        homeDirectory: "/Users/AEGISaegis"
    )

    static func current() -> AccountIdentity? {
        let real = getuid()
        let effective = geteuid()
        guard real == effective else { return nil }
        return identity(forUID: effective)
    }

    static func identity(forUID uid: uid_t) -> AccountIdentity? {
        guard uid != 0, let entry = getpwuid(uid) else { return nil }
        let name = String(cString: entry.pointee.pw_name)
        let home = String(cString: entry.pointee.pw_dir)
        guard !name.isEmpty, home.hasPrefix("/") else { return nil }
        return AccountIdentity(uid: uid, accountName: name, homeDirectory: home)
    }

    static func accountName(for uid: uid_t) -> String? {
        guard uid != 0, let entry = getpwuid(uid) else { return nil }
        let name = String(cString: entry.pointee.pw_name)
        return name.isEmpty ? nil : name
    }

    static func currentMatches(_ expected: AccountIdentity) -> Bool {
        current() == expected
    }

    static func expectedIdentity(for role: BridgeRole) -> AccountIdentity {
        switch role {
        case .manager: return manager
        case .agent: return agent
        }
    }
}

enum CodeSignatureError: Error {
    case invalidPin
    case selfSignatureUnavailable
}

enum AppSignatureStatus: String {
    case verifiedRecorded = "verified_recorded"
    case verifiedOtherBuild = "verified_other_build"
    case notInstalled = "not_installed"
    case invalid = "invalid"

    var explanation: String {
        switch self {
        case .verifiedRecorded:
            return "Signature and recorded code hash match."
        case .verifiedOtherBuild:
            return "Signature is valid, but the code hash differs from the recorded build."
        case .notInstalled:
            return "The approved application is not present at its fixed path."
        case .invalid:
            return "The application signature or bundle identifier is not valid."
        }
    }
}

enum CodeSignatureIdentity {
    static func validPin(_ value: String) -> Bool {
        value.utf8.count == 40 &&
            value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            value != String(repeating: "0", count: 40)
    }

    /// The expected peer pin is this executable's own kernel-backed CDHash.
    /// A different build cannot impersonate either endpoint.
    static func ownCDHash() throws -> String {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess,
              let code else { throw CodeSignatureError.selfSignatureUnavailable }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode else { throw CodeSignatureError.selfSignatureUnavailable }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let unique = dictionary[kSecCodeInfoUnique as String] as? Data,
              unique.count == 20 else { throw CodeSignatureError.selfSignatureUnavailable }
        let value = unique.map { String(format: "%02x", $0) }.joined()
        guard validPin(value) else { throw CodeSignatureError.invalidPin }
        return value
    }

    static func verifySelf(expectedHash: String) throws {
        guard validPin(expectedHash) else { throw CodeSignatureError.invalidPin }
        try PeerIdentity.verifyProcess(pid: getpid(), expectedHash: expectedHash)
    }

    static func inspectApp(
        path: String,
        expectedIdentifier: String,
        recordedCDHash: String
    ) -> AppSignatureStatus {
        guard FileManager.default.fileExists(atPath: path),
              !expectedIdentifier.isEmpty,
              validPin(recordedCDHash) else { return .notInstalled }

        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL,
                                          SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode else { return .invalid }

        var requirement: SecRequirement?
        let text = "identifier \"\(expectedIdentifier)\"" as CFString
        guard SecRequirementCreateWithString(text, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(), requirement) == errSecSuccess
        else { return .invalid }

        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let identifier = dictionary[kSecCodeInfoIdentifier as String] as? String,
              identifier == expectedIdentifier,
              let unique = dictionary[kSecCodeInfoUnique as String] as? Data,
              unique.count == 20 else { return .invalid }

        let observed = unique.map { String(format: "%02x", $0) }.joined()
        return observed == recordedCDHash ? .verifiedRecorded : .verifiedOtherBuild
    }
}

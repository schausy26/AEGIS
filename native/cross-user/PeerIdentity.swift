import Darwin
import Foundation
import Security

/// Proof-of-concept only. The caller must obtain the expected code hash from
/// trusted configuration, not from the peer or from a world-writable path.
enum PeerIdentityError: Error { case invalidHash, tokenUnavailable, codeUnavailable, invalidSignature }

enum PeerIdentity {
    static func verify(socket: Int32, expectedHash: String) throws {
        guard expectedHash.utf8.count == 40,
              expectedHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw PeerIdentityError.invalidHash }

        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              length == MemoryLayout<audit_token_t>.size else { throw PeerIdentityError.tokenUnavailable }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: data] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess,
              let code else { throw PeerIdentityError.codeUnavailable }
        var requirement: SecRequirement?
        let text = "cdhash H\"\(expectedHash)\"" as CFString
        guard SecRequirementCreateWithString(text, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement,
              SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
        else { throw PeerIdentityError.invalidSignature }
    }
}

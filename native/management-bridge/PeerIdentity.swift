import Darwin
import Foundation
import Security

/// Vendored from the reviewed Phase 2.2 IPC revision 550369c. The expected hash
/// is derived from the caller's own kernel-backed signature, not from a peer or
/// a writable file.
enum PeerIdentityError: Error { case invalidHash, tokenUnavailable, codeUnavailable, invalidSignature }

enum PeerIdentity {
    static func verifyProcess(pid: pid_t, expectedHash: String) throws {
        guard pid > 0, expectedHash.utf8.count == 40,
              expectedHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw PeerIdentityError.invalidHash }
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess,
              let code else { throw PeerIdentityError.codeUnavailable }
        var requirement: SecRequirement?
        let text = "cdhash H\"\(expectedHash)\"" as CFString
        guard SecRequirementCreateWithString(text, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
        else { throw PeerIdentityError.invalidSignature }
    }
    static func verify(socket: Int32, expectedHash: String) throws {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              length == MemoryLayout<audit_token_t>.size else { throw PeerIdentityError.tokenUnavailable }
        try verify(token: token, expectedHash: expectedHash)
    }

    static func verify(token: audit_token_t, expectedHash: String) throws {
        guard expectedHash.utf8.count == 40,
              expectedHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw PeerIdentityError.invalidHash }

        let data = withUnsafeBytes(of: token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: data] as CFDictionary
        var code: SecCode?
        let lookup = SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code)
        #if AEGIS_AUTH_FIXTURE
        report("SecCodeCopyGuestWithAttributes", step: "audit_guest", status: lookup)
        #endif
        guard lookup == errSecSuccess, let code else { throw PeerIdentityError.codeUnavailable }
        #if AEGIS_AUTH_FIXTURE
        let validity = SecCodeCheckValidity(code, SecCSFlags(), nil)
        report("SecCodeCheckValidity", step: "dynamic_validity", status: validity)
        if validity != errSecSuccess { reportValidityDetails(code, requirement: nil, step: "dynamic_validity") }

        var resolved: SecStaticCode?
        let staticStatus = SecCodeCopyStaticCode(code, SecCSFlags(), &resolved)
        report("SecCodeCopyStaticCode", step: "guest_backing_signature", status: staticStatus)
        if staticStatus == errSecSuccess, let resolved {
            reportBackingSignature(resolved, expectedHash: expectedHash)
        }
        #endif
        var requirement: SecRequirement?
        let text = "cdhash H\"\(expectedHash)\"" as CFString
        let prepared = SecRequirementCreateWithString(text, SecCSFlags(), &requirement)
        #if AEGIS_AUTH_FIXTURE
        report("SecRequirementCreateWithString", step: "requirement_compile", status: prepared)
        #endif
        guard prepared == errSecSuccess, let requirement else { throw PeerIdentityError.invalidSignature }
        let checked = SecCodeCheckValidity(code, SecCSFlags(), requirement)
        #if AEGIS_AUTH_FIXTURE
        report("SecCodeCheckValidity", step: "pinned_requirement", status: checked)
        if checked != errSecSuccess { reportValidityDetails(code, requirement: requirement, step: "pinned_requirement") }
        #endif
        guard checked == errSecSuccess else { throw PeerIdentityError.invalidSignature }
    }

    #if AEGIS_AUTH_FIXTURE
    private static func reportBackingSignature(_ staticCode: SecStaticCode, expectedHash: String) {
        // This reports accessibility of Security.framework's resolved path only.
        // The path and all signing dictionary values stay out of the log.
        var resolvedPath: CFURL?
        let pathStatus = SecCodeCopyPath(staticCode, SecCSFlags(), &resolvedPath)
        report("SecCodeCopyPath", step: "guest_path", status: pathStatus)
        if let path = (resolvedPath as URL?)?.path {
            let result = access(path, R_OK)
            let failure = result == 0 ? 0 : errno
            print("security_step=guest_file_readable errno=\(failure)")
        }

        var info: CFDictionary?
        let signingStatus = SecCodeCopySigningInformation(staticCode, SecCSFlags(), &info)
        report("SecCodeCopySigningInformation", step: "signing_information", status: signingStatus)
        let observed = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
        let comparison: String
        if signingStatus == errSecSuccess, let observed {
            let hex = observed.map { String(format: "%02x", $0) }.joined()
            comparison = hex == expectedHash ? "MATCH" : "MISMATCH"
        } else {
            comparison = "UNAVAILABLE"
        }
        print("security_step=resolved_signature_cdhash result=\(comparison)")
    }

    private static func report(_ api: String, step: String, status: OSStatus) {
        print("security_step=\(step) api=\(api) osstatus=\(status)")
        fflush(stdout)
    }

    private static func reportValidityDetails(_ code: SecCode, requirement: SecRequirement?, step: String) {
        var details: Unmanaged<CFError>?
        let status = SecCodeCheckValidityWithErrors(code, SecCSFlags(), requirement, &details)
        report("SecCodeCheckValidityWithErrors", step: step, status: status)
        var next = details.map { $0.takeRetainedValue() as Error as NSError }
        for _ in 0..<3 {
            guard let error = next else { break }
            let domain: String
            switch error.domain {
            case NSOSStatusErrorDomain: domain = "OSSTATUS"
            case NSPOSIXErrorDomain: domain = "POSIX"
            case NSCocoaErrorDomain: domain = "COCOA"
            default: domain = "OTHER"
            }
            print("security_step=\(step) error_domain=\(domain) code=\(error.code)")
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        fflush(stdout)
    }
    #endif
}

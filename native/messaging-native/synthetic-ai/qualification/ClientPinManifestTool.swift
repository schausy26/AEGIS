import CryptoKit
import Foundation

// Offline operator helper for the Phase 5.3 signed client-pin manifest.
// It never changes keychain, trust, ACLs, LaunchAgents or installed apps.
// Private keys and manifests are written only to the paths the operator names.

private func refuse(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("REFUSED: " + message + "\n").utf8))
    exit(2)
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("ERROR: " + message + "\n").utf8))
    exit(1)
}

private func validPin(_ pin: String) -> Bool {
    pin.utf8.count == 40 &&
        pin.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

private func canonicalPayload(allowedClientUID: UInt32, generation: Int,
                              pins: [String]) -> String {
    "aegis-client-pin-manifest-v1\n" +
        "allowedClientUID=\(allowedClientUID)\n" +
        "generation=\(generation)\n" +
        "approvedClientPins=\(pins.joined(separator: ","))\n"
}

private func writeNewFile(_ data: Data, to path: String, mode: mode_t) -> Bool {
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    let written = data.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        return Darwin.write(fd, base, data.count)
    }
    return written == data.count && fsync(fd) == 0 && fchmod(fd, mode) == 0
}

private func usage() -> Never {
    refuse("""
    Usage:
      client-pin-manifest.sh generate-keypair <private-key-file> <public-key-file>
      client-pin-manifest.sh sign-manifest <private-key-file> <generation> <pin[,pin...]> <output-file>
      client-pin-manifest.sh verify-manifest <public-key-base64> <manifest-file>
    """)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { usage() }

switch command {
case "generate-keypair":
    guard arguments.count == 3 else { usage() }
    let privatePath = arguments[1]
    let publicPath = arguments[2]
    guard !FileManager.default.fileExists(atPath: privatePath),
          !FileManager.default.fileExists(atPath: publicPath) else {
        refuse("output path already exists; keep the old key for rollback")
    }
    let key = Curve25519.Signing.PrivateKey()
    let privateData = Data((key.rawRepresentation.base64EncodedString() + "\n").utf8)
    let publicText = key.publicKey.rawRepresentation.base64EncodedString()
    guard writeNewFile(privateData, to: privatePath, mode: 0o600) else {
        fail("could not write private key file")
    }
    guard writeNewFile(Data((publicText + "\n").utf8), to: publicPath, mode: 0o644) else {
        fail("could not write public key file")
    }
    print("PRIVATE_KEY_FILE=\(privatePath)")
    print("PUBLIC_KEY_FILE=\(publicPath)")
    print("PUBLIC_KEY_BASE64=\(publicText)")
    print("PRIVATE_KEY_MODE=0600")

case "sign-manifest":
    guard arguments.count == 5 else { usage() }
    let privatePath = arguments[1]
    let generationText = arguments[2]
    let pinText = arguments[3]
    let outputPath = arguments[4]
    guard let generation = Int(generationText), (1...1_000_000_000).contains(generation) else {
        refuse("generation must be an integer from 1 to 1000000000")
    }
    let pins = pinText.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
    guard !pins.isEmpty, pins.count <= 8 else {
        refuse("one to eight client pin hashes are required")
    }
    guard pins.allSatisfy(validPin) else {
        refuse("every client pin must be exactly 40 lowercase hex characters")
    }
    guard Set(pins).count == pins.count else {
        refuse("client pins must not repeat")
    }
    let sortedPins = pins.sorted()
    guard !FileManager.default.fileExists(atPath: outputPath) else {
        refuse("output manifest already exists; write a new generation file")
    }
    guard let privateText = try? String(contentsOfFile: privatePath, encoding: .utf8),
          let privateData = Data(base64Encoded: privateText.trimmingCharacters(in: .whitespacesAndNewlines)),
          privateData.count == 32,
          let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: privateData) else {
        refuse("private key file must contain base64 for a 32-byte Ed25519 key")
    }
    let payload = canonicalPayload(allowedClientUID: 501, generation: generation,
                                   pins: sortedPins)
    guard let signature = try? privateKey.signature(for: Data(payload.utf8)) else {
        fail("could not sign manifest")
    }
    let object: [String: Any] = [
        "version": 1,
        "allowedClientUID": 501,
        "generation": generation,
        "approvedClientPins": sortedPins,
        "signature": signature.base64EncodedString(),
    ]
    guard let json = try? JSONSerialization.data(withJSONObject: object,
                                                 options: [.sortedKeys]),
          json.count <= 4_096,
          writeNewFile(json, to: outputPath, mode: 0o600) else {
        fail("could not write signed manifest")
    }
    print("MANIFEST_FILE=\(outputPath)")
    print("MANIFEST_GENERATION=\(generation)")
    print("MANIFEST_PIN_COUNT=\(sortedPins.count)")
    print("MANIFEST_MODE=0600")

case "verify-manifest":
    guard arguments.count == 3 else { usage() }
    let publicText = arguments[1]
    let manifestPath = arguments[2]
    guard let publicData = Data(base64Encoded: publicText), publicData.count == 32,
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicData) else {
        refuse("public key must be base64 for a 32-byte Ed25519 key")
    }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: manifestPath)),
          data.count > 0, data.count <= 4_096,
          let parsed = try? JSONSerialization.jsonObject(with: data),
          let object = parsed as? [String: Any],
          object["version"] as? Int == 1,
          object["allowedClientUID"] as? Int == 501,
          let generation = object["generation"] as? Int,
          (1...1_000_000_000).contains(generation),
          let pins = object["approvedClientPins"] as? [String],
          !pins.isEmpty, pins.count <= 8,
          pins.allSatisfy(validPin), pins == pins.sorted(), Set(pins).count == pins.count,
          let signatureText = object["signature"] as? String,
          let signature = Data(base64Encoded: signatureText),
          signature.count == 64 else {
        fail("manifest is malformed")
    }
    let payload = Data(canonicalPayload(allowedClientUID: 501, generation: generation,
                                        pins: pins).utf8)
    guard publicKey.isValidSignature(signature, for: payload) else {
        fail("manifest signature is invalid")
    }
    print("MANIFEST_SIGNATURE=VALID")
    print("MANIFEST_GENERATION=\(generation)")
    print("MANIFEST_PINS=\(pins.joined(separator: ","))")

default:
    usage()
}

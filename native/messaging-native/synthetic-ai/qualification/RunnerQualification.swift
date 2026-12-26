import Darwin
import CryptoKit
import Foundation
import Security

enum QualificationScope {
    #if AEGIS_MODEL_FIXTURE
    static let runtimePrefix = "aegis-qualification-mock."
    static let lockPrefix = "aegis-qualification-mock"
    #else
    // Coordinate with any earlier AEGIS local model runner.
    static let runtimePrefix = "aegis-model-probe."
    static let lockPrefix = "aegis-model-run"
    #endif

    static func enterCleanWorkingDirectory(_ path: String) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw TransportError.unsafePath }
        defer { close(fd) }
        var entry = stat()
        guard fstat(fd, &entry) == 0, entry.st_uid == geteuid(),
              entry.st_mode & 0o7777 == 0o700, fchdir(fd) == 0,
              try FileManager.default.contentsOfDirectory(atPath: ".").isEmpty
        else { throw TransportError.unsafePath }
    }
}

enum QualifiedRunner {
    static let directory = "/Users/exampleuser/Library/Application Support/AEGIS/Inference Runtimes/ollama-0.40.21-llama-b12973"
    static let path = directory + "/llama-server"
    static let cdhash = "0f82e45f0ac6b8798d72d05be69e09580b0ead22"
    static let digest = "6b4a17e267855495cfe0f5c0eda326961860e7078a8086b58c106059c2911b21"
    static let runnerSize: off_t = 21_939_744
    static let model = "/Users/exampleuser/Projects/AEGIS/local-ai-evaluation/models/blobs/sha256-8ecb5d4ad6172c63f9cbf1a07a04e525985a8a11a6e516da02b674c4010de716"
    static let modelSize: off_t = 13_793_422_816

    static func verifyOnDisk() throws {
        var entry = stat()
        guard geteuid() == 501,
              URL(fileURLWithPath: directory).resolvingSymlinksInPath().path == directory,
              lstat(directory, &entry) == 0, entry.st_uid == 501,
              entry.st_mode & mode_t(S_IFMT) == S_IFDIR, entry.st_mode & 0o7777 == 0o700,
              Set(try FileManager.default.contentsOfDirectory(atPath: directory)) == ["llama-server", "licenses"],
              lstat(directory + "/licenses", &entry) == 0, entry.st_uid == 501,
              entry.st_mode & mode_t(S_IFMT) == S_IFDIR, entry.st_mode & 0o7777 == 0o500,
              lstat(path, &entry) == 0, entry.st_uid == 501, entry.st_nlink == 1,
              entry.st_mode & mode_t(S_IFMT) == S_IFREG, entry.st_mode & 0o7777 == 0o500,
              entry.st_size == runnerSize,
              lstat(model, &entry) == 0, entry.st_mode & mode_t(S_IFMT) == S_IFREG,
              entry.st_size == modelSize, entry.st_mode & 0o022 == 0 else {
            throw TransportError.unsafePath
        }

        var code: SecStaticCode?
        var requirement: SecRequirement?
        let vendorPin = """
        anchor apple generic and certificate leaf[subject.OU] = "3MU9H2V9Y9" \
        and identifier "ai.ollama.ollama" and cdhash H"\(cdhash)"
        """ as CFString
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(vendorPin, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
        else { throw PeerIdentityError.invalidSignature }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw PeerIdentityError.invalidSignature
        }
    }
}

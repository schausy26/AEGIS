import CryptoKit
import Darwin
import Foundation

// Reviewed bridge modules and their pinned content hashes. The listener never
// executes the module path directly: it reads and hashes these files once, then
// writes the exact verified bytes into a private directory and runs that copy.
// This removes the hash-check-to-execution race and protects transitive imports
// (sessions, dashboard, fixture, snapshot), not only the entry point.
enum CrimsonBridgePins {
    static let files: [(name: String, sha256: String)] = [
        ("bridge.mjs", "d5cb1ed98e940a2bad475cdf59dbfeed0be712942a1ca03cf0ec89a030fcedf8"),
        ("dashboard.mjs", "5e7aa75b317adc0101cc338c4bd61cf93526bb63b0bb371e3c4e3b26e2ed98ae"),
        ("fixture.mjs", "d3b1edeb8f13da8cc582ed3c5427426c2f26b247630db96e8d5268760002beaa"),
        ("sessions.mjs", "622709bb7770da8796734f2d3e2eaec09417b9451db309aaad21a29e69276225"),
        ("snapshot.mjs", "7d0f663fdece4cddc40d1f40cb4fd97fd57532a2aabf612bb40f217e8ce01fc8"),
    ]

    static let names = files.map(\.name)

    static func pin(for name: String) -> String? {
        files.first(where: { $0.name == name })?.sha256
    }
}

enum CrimsonResourceError: Error {
    case moduleDirectoryUnavailable
    case unsafeModuleDirectory
    case unsafeModuleFile
    case moduleTooLarge
    case moduleChangedDuringRead
    case moduleIntegrityFailure
    case unsafeNodeExecutable
    case stagingFailure
}

enum CrimsonRuntimeResources {
    static let nodeExecutable = "/usr/local/bin/node"
    static let maxModuleBytes = 1_048_576
    private static let bundleMarker = "/Contents/MacOS/"

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Resolve the reviewed modules. A bundled app uses its own signed
    /// `Contents/Resources/crimson-hour` directory; a developer console binary
    /// keeps the repository layout. No repository path is used at runtime when
    /// the executable lives inside an app bundle.
    static func moduleDirectory(executablePath: String? = CommandLine.arguments.first) throws -> URL {
        guard let raw = executablePath, !raw.isEmpty else {
            throw CrimsonResourceError.moduleDirectoryUnavailable
        }
        let executable = URL(fileURLWithPath: raw).standardizedFileURL
        let path = executable.path
        let directory: URL
        if let range = path.range(of: bundleMarker, options: .backwards) {
            let contents = String(path[..<range.lowerBound]) + "/Contents"
            directory = URL(fileURLWithPath: contents, isDirectory: true)
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent("crimson-hour", isDirectory: true)
        } else {
            // .build/pilot-console/pilot-console -> repository root.
            directory = executable.deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("native/crimson-hour", isDirectory: true)
        }
        try requireSafeDirectory(directory.path)
        return directory
    }

    static func requireSafeDirectory(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_mode & 0o022 == 0 else {
            throw CrimsonResourceError.unsafeModuleDirectory
        }
    }

    /// The Node binary must be root-owned, not group/world writable and must sit
    /// in a root-owned, non-writable directory chain. A UID 501 compromise then
    /// cannot replace the interpreter used by the UID 502 listener.
    static func vettedNode(_ path: String = nodeExecutable) throws -> URL {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == 0, info.st_gid == 0,
              info.st_mode & 0o022 == 0,
              FileManager.default.isExecutableFile(atPath: path) else {
            throw CrimsonResourceError.unsafeNodeExecutable
        }
        var ancestor = URL(fileURLWithPath: path).deletingLastPathComponent().path
        while ancestor != "/" && !ancestor.isEmpty {
            var parent = stat()
            guard lstat(ancestor, &parent) == 0,
                  parent.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  parent.st_uid == 0, parent.st_mode & 0o022 == 0 else {
                throw CrimsonResourceError.unsafeNodeExecutable
            }
            ancestor = URL(fileURLWithPath: ancestor).deletingLastPathComponent().path
        }
        return URL(fileURLWithPath: path)
    }

    /// Read one module with the reviewed identity checks and hash it from the
    /// same bytes that are returned.
    static func verifiedModule(at directory: URL, name: String,
                               expected: String) throws -> Data {
        let path = directory.appendingPathComponent(name).path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CrimsonResourceError.unsafeModuleFile }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0,
              before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              before.st_nlink == 1,
              before.st_size > 0, before.st_size <= maxModuleBytes else {
            throw CrimsonResourceError.unsafeModuleFile
        }
        var data = Data(count: Int(before.st_size))
        let total = data.count
        var offset = 0
        while offset < total {
            let count = data.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), total - offset)
            }
            if count <= 0 { throw CrimsonResourceError.unsafeModuleFile }
            offset += count
        }
        var after = stat()
        guard fstat(fd, &after) == 0,
              after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw CrimsonResourceError.moduleChangedDuringRead
        }
        var current = stat()
        guard lstat(path, &current) == 0, current.st_dev == before.st_dev,
              current.st_ino == before.st_ino else {
            throw CrimsonResourceError.moduleChangedDuringRead
        }
        guard sha256(data) == expected else {
            throw CrimsonResourceError.moduleIntegrityFailure
        }
        return data
    }

    /// Write the verified bytes into a fresh private directory. The returned
    /// path is owned by this process, mode 0700, so no other account can swap a
    /// module between verification and execution.
    static func stageModules(from directory: URL,
                             parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        var template = Array((parent.path + "/aegis-crimson.XXXXXX").utf8CString)
        guard let created = mkdtemp(&template) else {
            throw CrimsonResourceError.stagingFailure
        }
        let root = URL(fileURLWithPath: String(cString: created), isDirectory: true)
        do {
            var info = stat()
            guard lstat(root.path, &info) == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  info.st_uid == geteuid(),
                  info.st_mode & 0o7777 == 0o700 else {
                throw CrimsonResourceError.stagingFailure
            }
            for file in CrimsonBridgePins.files {
                let data = try verifiedModule(at: directory, name: file.name, expected: file.sha256)
                let target = root.appendingPathComponent(file.name)
                let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw CrimsonResourceError.stagingFailure }
                let written = data.withUnsafeBytes { buffer -> Int in
                    guard let base = buffer.baseAddress else { return -1 }
                    return write(fd, base, data.count)
                }
                guard written == data.count, fsync(fd) == 0 else {
                    close(fd)
                    throw CrimsonResourceError.stagingFailure
                }
                close(fd)
            }
            return root
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    static func removeStaged(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }
}

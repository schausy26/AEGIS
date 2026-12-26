import Darwin
import Foundation

// Phase 4.0A read-only snapshot provider seam. The snapshot is written by a
// supervised capture step under the Crimson Hub account (UID 501) and read once
// by the listener account (UID 502). Every read checks the file type, owner,
// permissions, link count and size. Content stays untrusted data: schema,
// freshness and availability checks happen in the reviewed snapshot module
// through the native bridge, with the listener's trusted clock.
// No portal, browser, Messages, credential or network access is used here.

enum CrimsonSnapshotError: Error, Equatable {
    case unavailable
    case unsafeDirectory
    case unsafeOwner
    case unsafePermissions
    case notRegularFile
    case emptyFile
    case tooLarge
    case changedDuringRead
    case malformedDocument
}

struct CrimsonSnapshotPolicy: Equatable {
    // UID 502's Library is mode 0700 and owned by UID 502, so a UID 501
    // writer cannot create or maintain a directory inside it. Use a dedicated
    // directory under sticky /Users/Shared instead. The directory is created
    // once by UID 501 with mode 0700 and files 0600, plus UID 502 search/read ACLs.
    static let defaultPath = "/Users/Shared/AEGIS Crimson Snapshot/snapshot.json"
    static let defaultOwner: uid_t = 501
    static let defaultMaxBytes = 262_144

    let path: String
    let owner: uid_t
    let maxBytes: Int

    init(path: String = CrimsonSnapshotPolicy.defaultPath,
         owner: uid_t = CrimsonSnapshotPolicy.defaultOwner,
         maxBytes: Int = CrimsonSnapshotPolicy.defaultMaxBytes) {
        self.path = path
        self.owner = owner
        self.maxBytes = maxBytes
    }
}

enum CrimsonSnapshotReader {
    /// Directories in the chain are checked too: a snapshot file is only useful
    /// if the listener account can traverse to it, and a writable directory
    /// would let another account replace the file.
    static func requireSafeDirectory(_ path: String, owner: uid_t) throws {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == owner,
              info.st_mode & 0o022 == 0 else {
            throw CrimsonSnapshotError.unsafeDirectory
        }
    }

    static func read(_ policy: CrimsonSnapshotPolicy,
                     afterOpen: (() -> Void)? = nil) throws -> Data {
        try readWithMetadata(policy, afterOpen: afterOpen).data
    }

    /// Return the checked bytes with the file's modification time. Phase 5 uses
    /// the modification time only for a legacy undated provider state so it
    /// still expires automatically without trusting a timestamp in the file.
    static func readWithMetadata(_ policy: CrimsonSnapshotPolicy,
                                 privateMode: Bool = false, afterOpen: (() -> Void)? = nil) throws -> (data: Data, modifiedAt: Date) {
        let fd = open(policy.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CrimsonSnapshotError.unavailable }
        defer { close(fd) }

        var before = stat()
        guard fstat(fd, &before) == 0 else { throw CrimsonSnapshotError.unavailable }
        guard before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw CrimsonSnapshotError.notRegularFile
        }
        guard before.st_uid == policy.owner else { throw CrimsonSnapshotError.unsafeOwner }
        guard before.st_mode & 0o022 == 0 else { throw CrimsonSnapshotError.unsafePermissions }
        guard before.st_nlink == 1 else { throw CrimsonSnapshotError.notRegularFile }
        guard before.st_size > 0 else { throw CrimsonSnapshotError.emptyFile }
        guard before.st_size <= policy.maxBytes else { throw CrimsonSnapshotError.tooLarge }
        // The writable-directory check runs after the file identity checks so a
        // wrong owner and a writable directory give distinct refusals.
        let parent = URL(fileURLWithPath: policy.path).deletingLastPathComponent().path
        try requireSafeDirectory(parent, owner: policy.owner)

        if privateMode {
            var directory = stat()
            guard before.st_mode & 0o7777 == 0o600, lstat(parent, &directory) == 0,
                  directory.st_mode & 0o7777 == 0o700 else { throw CrimsonSnapshotError.unsafePermissions }
        }
        afterOpen?()

        var data = Data(count: Int(before.st_size))
        let total = data.count
        var offset = 0
        while offset < total {
            let count = data.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), total - offset)
            }
            if count <= 0 { throw CrimsonSnapshotError.unavailable }
            offset += count
        }

        var after = stat()
        guard fstat(fd, &after) == 0,
              after.st_size == before.st_size, after.st_nlink == 1,
              after.st_mode == before.st_mode, after.st_uid == before.st_uid,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw CrimsonSnapshotError.changedDuringRead
        }
        // A rename over the path during the read must not be accepted.
        var current = stat()
        guard lstat(policy.path, &current) == 0,
              current.st_dev == before.st_dev,
              current.st_ino == before.st_ino else {
            throw CrimsonSnapshotError.changedDuringRead
        }
        let modifiedAt = Date(timeIntervalSince1970:
            TimeInterval(after.st_mtimespec.tv_sec) +
            TimeInterval(after.st_mtimespec.tv_nsec) / 1_000_000_000)
        return (data, modifiedAt)
    }

    /// Parse the bounded bytes into a JSON object. Schema validation stays in
    /// the reviewed snapshot module; this step only refuses non-object roots.
    static func document(_ policy: CrimsonSnapshotPolicy) throws -> [String: Any] {
        try documentWithMetadata(policy).document
    }

    static func documentWithMetadata(_ policy: CrimsonSnapshotPolicy)
        throws -> (document: [String: Any], modifiedAt: Date) {
        let loaded = try readWithMetadata(policy)
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: loaded.data, options: [])
        } catch {
            throw CrimsonSnapshotError.malformedDocument
        }
        guard let object = parsed as? [String: Any] else {
            throw CrimsonSnapshotError.malformedDocument
        }
        return (object, loaded.modifiedAt)
    }
}

enum CrimsonSnapshotFeature {
    static let enableVariable = "AEGIS_CRIMSON_SNAPSHOT"
    static let killSwitchPath = "/Users/AEGISaegis/Library/AEGIS Ping Runtime/crimson-snapshot.disabled"

    /// nil means "could not tell", which disables the feature.
    static func killSwitchPresent(_ path: String) -> Bool? {
        var info = stat()
        if lstat(path, &info) == 0 { return true }
        return errno == ENOENT || errno == ENOTDIR ? false : nil
    }

    /// Default off. The exact value "1" enables it and the kill switch always
    /// wins. An unreadable kill-switch path also fails closed.
    static func isEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        killSwitch: String = CrimsonSnapshotFeature.killSwitchPath,
        probe: (String) -> Bool? = CrimsonSnapshotFeature.killSwitchPresent
    ) -> Bool {
        guard environment[enableVariable] == "1" else { return false }
        guard let present = probe(killSwitch) else { return false }
        return !present
    }
}

enum CrimsonReplyMode: Equatable {
    case simulated
    case snapshot
}

enum CrimsonLookupSource: Equatable {
    case simulated
    case snapshot(CrimsonSnapshotPolicy)

    var replyMode: CrimsonReplyMode {
        switch self {
        case .simulated: return .simulated
        case .snapshot: return .snapshot
        }
    }
}

enum CrimsonSnapshotClock {
    static func iso8601(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

/// Resolve the enabled provider once at listener start. With the flag off the
/// console/fixture provider stays in use, unchanged.
enum CrimsonProvider {
    static func source(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        policy: CrimsonSnapshotPolicy = CrimsonSnapshotPolicy(),
        killSwitch: String = CrimsonSnapshotFeature.killSwitchPath,
        probe: (String) -> Bool? = CrimsonSnapshotFeature.killSwitchPresent
    ) -> CrimsonLookupSource {
        CrimsonSnapshotFeature.isEnabled(environment: environment, killSwitch: killSwitch,
                                         probe: probe)
            ? .snapshot(policy) : .simulated
    }
}

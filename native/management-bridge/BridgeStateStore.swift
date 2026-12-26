import CryptoKit
import Darwin
import Foundation
import SQLite3

func bridgePOSIXReason(_ code: Int32) -> String {
    if let text = strerror(code) {
        return "\(String(cString: text)) (errno \(code))"
    }
    return "system error \(code)"
}

func bridgeSQLiteReason(_ code: Int32) -> String {
    if let text = sqlite3_errstr(code) {
        return "\(String(cString: text)) (code \(code))"
    }
    return "SQLite error \(code)"
}

func bridgeModeString(_ mode: mode_t) -> String {
    String(format: "%04o", Int(mode & 0o7777))
}

enum BridgeStateError: Error {
    case invalidPath(path: String)
    case directoryInspectFailed(path: String, role: String, errno: Int32)
    case directoryCreateFailed(path: String, role: String, errno: Int32)
    case unsafeDirectory(path: String, role: String, reason: String)
    case fileInspectFailed(path: String, role: String, errno: Int32)
    case fileCreateFailed(path: String, role: String, errno: Int32)
    case fileOpenFailed(path: String, role: String, errno: Int32)
    case unsafeFile(path: String, role: String, reason: String)
    case lockBusy(path: String, role: String)
    case lockFailed(path: String, role: String, errno: Int32)
    case identityChanged(path: String, role: String)
    case ledgerInvalid(path: String, reason: String)
    case ledgerFull
    case closed
    case sqlite(Int32)

    var startupExplanation: String {
        switch self {
        case .invalidPath(let path):
            return "The configured path is not valid: \(path)."
        case .directoryInspectFailed(let path, let role, let code):
            return "Could not inspect \(role) at \(path): \(bridgePOSIXReason(code))."
        case .directoryCreateFailed(let path, let role, let code):
            return "Could not create \(role) at \(path): \(bridgePOSIXReason(code)). Check that the parent folder belongs to this account and is writable."
        case .unsafeDirectory(let path, let role, let reason):
            return "The \(role) at \(path) failed a safety check: \(reason)"
        case .fileInspectFailed(let path, let role, let code):
            return "Could not inspect \(role) at \(path): \(bridgePOSIXReason(code))."
        case .fileCreateFailed(let path, let role, let code):
            return "Could not create \(role) at \(path): \(bridgePOSIXReason(code))."
        case .fileOpenFailed(let path, let role, let code):
            return "Could not open \(role) at \(path): \(bridgePOSIXReason(code))."
        case .unsafeFile(let path, let role, let reason):
            return "The \(role) at \(path) failed a safety check: \(reason)"
        case .lockBusy(let path, let role):
            return "Another bridge agent already holds \(role) at \(path)."
        case .lockFailed(let path, let role, let code):
            return "Could not lock \(role) at \(path): \(bridgePOSIXReason(code))."
        case .identityChanged(let path, let role):
            return "The \(role) at \(path) changed during startup. Startup refused."
        case .ledgerInvalid(let path, let reason):
            return "The replay ledger at \(path) is not valid: \(reason)"
        case .ledgerFull:
            return "The replay ledger is full. Review the existing state before restarting."
        case .closed:
            return "The replay ledger is closed."
        case .sqlite(let code):
            return "The replay ledger could not complete a SQLite operation: \(bridgeSQLiteReason(code))."
        }
    }
}

struct BridgeFileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

enum BridgePrivateDirectory {
    static func ensure(_ path: String, role: String = "private directory") throws {
        guard !path.isEmpty, path.hasPrefix("/"), !path.contains("\0"), path != "/" else {
            throw BridgeStateError.invalidPath(path: path)
        }
        var info = stat()
        if lstat(path, &info) != 0 {
            let code = errno
            guard code == ENOENT else {
                throw BridgeStateError.directoryInspectFailed(path: path, role: role, errno: code)
            }
            let parent = (path as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != path else {
                throw BridgeStateError.invalidPath(path: path)
            }
            try ensureParent(parent, role: role)
            if mkdir(path, 0o700) != 0 {
                let createCode = errno
                if createCode == EEXIST {
                    guard lstat(path, &info) == 0 else {
                        throw BridgeStateError.directoryInspectFailed(path: path, role: role, errno: errno)
                    }
                } else {
                    throw BridgeStateError.directoryCreateFailed(path: path, role: role, errno: createCode)
                }
            } else {
                guard chmod(path, 0o700) == 0 else {
                    throw BridgeStateError.unsafeDirectory(
                        path: path,
                        role: role,
                        reason: "Could not set mode 0700: \(bridgePOSIXReason(errno))."
                    )
                }
                guard lstat(path, &info) == 0 else {
                    throw BridgeStateError.directoryInspectFailed(path: path, role: role, errno: errno)
                }
            }
        }
        try verifyDirectoryInfo(info, path: path, role: role)
    }

    static func inspect(_ path: String, role: String) throws -> BridgeFileIdentity {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw BridgeStateError.directoryInspectFailed(path: path, role: role, errno: errno)
        }
        try verifyDirectoryInfo(info, path: path, role: role)
        return BridgeFileIdentity(info)
    }

    private static func verifyDirectoryInfo(_ info: stat, path: String, role: String) throws {
        let type = info.st_mode & mode_t(S_IFMT)
        if type == mode_t(S_IFLNK) {
            throw BridgeStateError.unsafeDirectory(
                path: path,
                role: role,
                reason: "It is a symbolic link, not a directory."
            )
        }
        if type != mode_t(S_IFDIR) {
            throw BridgeStateError.unsafeDirectory(path: path, role: role, reason: "It is not a directory.")
        }
        if info.st_uid != geteuid() {
            throw BridgeStateError.unsafeDirectory(
                path: path,
                role: role,
                reason: "It is owned by UID \(info.st_uid), not UID \(geteuid())."
            )
        }
        if (info.st_mode & 0o7777) != 0o700 {
            throw BridgeStateError.unsafeDirectory(
                path: path,
                role: role,
                reason: "It has mode \(bridgeModeString(info.st_mode)), but mode 0700 is required."
            )
        }
    }

    private static func ensureParent(_ path: String, role: String) throws {
        guard !path.isEmpty, path.hasPrefix("/"), !path.contains("\0") else {
            throw BridgeStateError.invalidPath(path: path)
        }
        var info = stat()
        if lstat(path, &info) == 0 {
            let type = info.st_mode & mode_t(S_IFMT)
            if type == mode_t(S_IFLNK) {
                throw BridgeStateError.unsafeDirectory(
                    path: path,
                    role: "parent of the \(role)",
                    reason: "It is a symbolic link, not a directory."
                )
            }
            if type != mode_t(S_IFDIR) {
                throw BridgeStateError.unsafeDirectory(
                    path: path,
                    role: "parent of the \(role)",
                    reason: "It is not a directory."
                )
            }
            return
        }
        let code = errno
        guard code == ENOENT else {
            throw BridgeStateError.directoryInspectFailed(
                path: path,
                role: "parent of the \(role)",
                errno: code
            )
        }
        guard path != "/" else {
            throw BridgeStateError.invalidPath(path: path)
        }
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != path else {
            throw BridgeStateError.invalidPath(path: path)
        }
        try ensureParent(parent, role: role)
        if mkdir(path, 0o700) != 0 {
            let createCode = errno
            if createCode != EEXIST {
                throw BridgeStateError.directoryCreateFailed(
                    path: path,
                    role: "parent of the \(role)",
                    errno: createCode
                )
            }
            guard lstat(path, &info) == 0 else {
                throw BridgeStateError.directoryInspectFailed(
                    path: path,
                    role: "parent of the \(role)",
                    errno: errno
                )
            }
            guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
                throw BridgeStateError.unsafeDirectory(
                    path: path,
                    role: "parent of the \(role)",
                    reason: "It is not a directory."
                )
            }
            return
        }
        guard chmod(path, 0o700) == 0 else {
            throw BridgeStateError.unsafeDirectory(
                path: path,
                role: "parent of the \(role)",
                reason: "Could not set mode 0700: \(bridgePOSIXReason(errno))."
            )
        }
    }
}

/// Private single-agent state: a locked directory and a durable SQLite replay ledger.
/// Admission is committed before the operation runs. A duplicate is refused even
/// after the agent restarts.
final class BridgeStateStore {
    static let maximumEntries = 10_000

    let directoryPath: String
    let lockPath: String
    let ledgerPath: String
    private let retentionMs: Int64

    private var database: OpaquePointer?
    private var lockFD: Int32 = -1
    private var folderID: BridgeFileIdentity?
    private var lockID: BridgeFileIdentity?
    private var ledgerID: BridgeFileIdentity?
    private var closed = false
    private let mutex = NSLock()

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directoryPath: String, retentionMs: Int64 = 60_000) throws {
        self.directoryPath = directoryPath
        self.lockPath = directoryPath + "/bridge.lock"
        self.ledgerPath = directoryPath + "/admissions.sqlite3"
        self.retentionMs = max(1, retentionMs)

        try BridgePrivateDirectory.ensure(directoryPath, role: "state directory")
        let folderID = try BridgePrivateDirectory.inspect(directoryPath, role: "state directory")

        var lockStat = stat()
        if lstat(lockPath, &lockStat) != 0 {
            let inspectCode = errno
            guard inspectCode == ENOENT else {
                throw BridgeStateError.fileInspectFailed(
                    path: lockPath,
                    role: "state lock file",
                    errno: inspectCode
                )
            }
            let created = open(lockPath, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            if created < 0 {
                let createCode = errno
                guard createCode == EEXIST else {
                    throw BridgeStateError.fileCreateFailed(
                        path: lockPath,
                        role: "state lock file",
                        errno: createCode
                    )
                }
            } else {
                Darwin.close(created)
            }
        }
        let lockID = try Self.inspectFile(lockPath, role: "state lock file")
        let fd = open(lockPath, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            throw BridgeStateError.fileOpenFailed(
                path: lockPath,
                role: "state lock file",
                errno: errno
            )
        }
        var keepLock = false
        defer { if !keepLock { Darwin.close(fd) } }

        var openedLock = stat()
        guard fstat(fd, &openedLock) == 0 else {
            throw BridgeStateError.fileInspectFailed(
                path: lockPath,
                role: "state lock file",
                errno: errno
            )
        }
        guard BridgeFileIdentity(openedLock) == lockID else {
            throw BridgeStateError.identityChanged(path: lockPath, role: "state lock file")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let lockCode = errno
            if lockCode == EWOULDBLOCK {
                throw BridgeStateError.lockBusy(path: lockPath, role: "state lock file")
            }
            throw BridgeStateError.lockFailed(
                path: lockPath,
                role: "state lock file",
                errno: lockCode
            )
        }
        guard try Self.inspectFile(lockPath, role: "state lock file") == lockID,
              try BridgePrivateDirectory.inspect(directoryPath, role: "state directory") == folderID else {
            throw BridgeStateError.identityChanged(path: directoryPath, role: "state directory")
        }

        let sidecarRole = "SQLite sidecar file"
        for suffix in ["-journal", "-wal", "-shm"] {
            let sidecarPath = ledgerPath + suffix
            var sidecar = stat()
            if lstat(sidecarPath, &sidecar) == 0 {
                throw BridgeStateError.unsafeFile(
                    path: sidecarPath,
                    role: sidecarRole,
                    reason: "An unexpected sidecar file exists. Review and remove it before restarting the agent."
                )
            }
            let sidecarCode = errno
            guard sidecarCode == ENOENT else {
                throw BridgeStateError.fileInspectFailed(
                    path: sidecarPath,
                    role: sidecarRole,
                    errno: sidecarCode
                )
            }
        }

        var ledgerStat = stat()
        if lstat(ledgerPath, &ledgerStat) != 0 {
            let inspectCode = errno
            guard inspectCode == ENOENT else {
                throw BridgeStateError.fileInspectFailed(
                    path: ledgerPath,
                    role: "replay ledger file",
                    errno: inspectCode
                )
            }
            let created = open(ledgerPath, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            if created < 0 {
                let createCode = errno
                guard createCode == EEXIST else {
                    throw BridgeStateError.fileCreateFailed(
                        path: ledgerPath,
                        role: "replay ledger file",
                        errno: createCode
                    )
                }
            } else {
                Darwin.close(created)
            }
        }
        let ledgerID = try Self.inspectFile(ledgerPath, role: "replay ledger file")

        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(
            ledgerPath, &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,
            nil
        )
        guard opened == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw BridgeStateError.ledgerInvalid(
                path: ledgerPath,
                reason: "SQLite could not open the file: \(bridgeSQLiteReason(opened))."
            )
        }
        var keepHandle = false
        defer {
            if !keepHandle {
                sqlite3_close(handle)
            }
        }

        do {
            guard try Self.inspectFile(ledgerPath, role: "replay ledger file") == ledgerID,
                  try BridgePrivateDirectory.inspect(directoryPath, role: "state directory") == folderID else {
                throw BridgeStateError.identityChanged(path: ledgerPath, role: "replay ledger file")
            }
            guard sqlite3_busy_timeout(handle, 1_000) == SQLITE_OK else {
                throw BridgeStateError.ledgerInvalid(
                    path: ledgerPath,
                    reason: "The SQLite busy timeout could not be set."
                )
            }
            try Self.execute(handle, "PRAGMA trusted_schema=OFF")
            guard try Self.scalar(handle, "PRAGMA journal_mode") == "delete" else {
                throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "The journal mode is not DELETE.")
            }
            guard try Self.scalar(handle, "PRAGMA quick_check(1)") == "ok" else {
                throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "The SQLite quick check failed.")
            }
            try Self.execute(handle, "PRAGMA synchronous=FULL")
            try Self.execute(handle, "PRAGMA fullfsync=ON")
            try Self.execute(handle, """
                CREATE TABLE IF NOT EXISTS admissions (
                    digest BLOB PRIMARY KEY,
                    request_id TEXT NOT NULL UNIQUE,
                    operation TEXT NOT NULL,
                    admitted_at_ms INTEGER NOT NULL,
                    expires_at_ms INTEGER NOT NULL
                )
                """)
            let tableCheck = "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='admissions'"
            let triggerCheck = "SELECT COUNT(*) FROM sqlite_master WHERE type='trigger'"
            let columnCheck = "SELECT COUNT(*) FROM pragma_table_info('admissions') WHERE name IN ('digest','request_id','operation','admitted_at_ms','expires_at_ms')"
            let digestCheck = "SELECT COUNT(*) FROM pragma_table_info('admissions') WHERE name='digest' AND upper(type)='BLOB' AND pk=1"
            guard try Self.scalar(handle, tableCheck) == "1" else {
                throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "The admissions table is missing.")
            }
            guard try Self.scalar(handle, triggerCheck) == "0" else {
                throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "Unexpected SQLite triggers exist.")
            }
            guard try Self.scalar(handle, columnCheck) == "5" else {
                throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "The admissions columns do not match.")
            }
            guard try Self.scalar(handle, digestCheck) == "1" else {
                throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "The admissions digest key does not match.")
            }
            guard try Self.count(handle) <= Self.maximumEntries else {
                throw BridgeStateError.ledgerFull
            }
        } catch let error as BridgeStateError {
            if case .sqlite(let code) = error {
                throw BridgeStateError.ledgerInvalid(
                    path: ledgerPath,
                    reason: "A SQLite operation failed: \(bridgeSQLiteReason(code))."
                )
            }
            throw error
        } catch {
            throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "SQLite returned an unexpected result.")
        }

        self.folderID = folderID
        self.lockID = lockID
        self.ledgerID = ledgerID
        self.lockFD = fd
        self.database = handle
        keepLock = true
        keepHandle = true
    }

    deinit {
        if let database { sqlite3_close(database) }
        if lockFD >= 0 { Darwin.close(lockFD) }
    }

    func close() {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed else { return }
        closed = true
        if let database {
            sqlite3_close(database)
            self.database = nil
        }
        if lockFD >= 0 {
            Darwin.close(lockFD)
            lockFD = -1
        }
    }

    func directoryHealthy() -> Bool {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, database != nil else { return false }
        return identityIsValidLocked()
    }

    func healthCheck() -> Bool {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, let database else { return false }
        guard identityIsValidLocked() else { return false }
        do {
            guard try Self.scalar(database, "PRAGMA quick_check(1)") == "ok",
                  try Self.count(database) <= Self.maximumEntries else { return false }
            return true
        } catch {
            return false
        }
    }

    func admissionCount() -> Int? {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, let database, identityIsValidLocked() else { return nil }
        return try? Self.count(database)
    }

    /// Returns true exactly once for a fresh request. Duplicate nonces or request IDs
    /// are refused without changing the ledger.
    func admit(_ request: BridgeRequest, nowMs: Int64, retentionMs: Int64? = nil) throws -> Bool {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, let database else { throw BridgeStateError.closed }
        guard identityIsValidLocked() else {
            throw BridgeStateError.identityChanged(path: directoryPath, role: "state directory")
        }
        guard sqlite3_get_autocommit(database) != 0 else {
            throw BridgeStateError.ledgerInvalid(path: ledgerPath, reason: "A transaction is already open.")
        }
        let digest = Data(SHA256.hash(data: Data(request.nonce.utf8)))
        let expiresAt = nowMs + max(1, retentionMs ?? self.retentionMs)
        try Self.execute(database, "BEGIN IMMEDIATE")
        do {
            try Self.removeExpired(database, nowMs: nowMs)
            if try Self.exists(database, digest: digest, requestID: request.requestID) {
                try Self.execute(database, "ROLLBACK")
                return false
            }
            guard try Self.count(database) < Self.maximumEntries else {
                throw BridgeStateError.ledgerFull
            }
            try Self.insert(
                database,
                digest: digest,
                request: request,
                admittedAtMs: nowMs,
                expiresAtMs: expiresAt
            )
            try Self.execute(database, "COMMIT")
            return true
        } catch {
            if sqlite3_get_autocommit(database) == 0 {
                _ = sqlite3_exec(database, "ROLLBACK", nil, nil, nil)
            }
            throw error
        }
    }

    private func identityIsValidLocked() -> Bool {
        guard let folderID, let lockID, let ledgerID else { return false }
        guard let currentFolder = try? BridgePrivateDirectory.inspect(directoryPath, role: "state directory"),
              let currentLock = try? Self.inspectFile(lockPath, role: "state lock file"),
              let currentLedger = try? Self.inspectFile(ledgerPath, role: "replay ledger file") else {
            return false
        }
        return currentFolder == folderID && currentLock == lockID && currentLedger == ledgerID
    }

    private static func inspectFile(_ path: String, role: String) throws -> BridgeFileIdentity {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw BridgeStateError.fileInspectFailed(path: path, role: role, errno: errno)
        }
        let type = info.st_mode & mode_t(S_IFMT)
        if type == mode_t(S_IFLNK) {
            throw BridgeStateError.unsafeFile(
                path: path,
                role: role,
                reason: "It is a symbolic link, not a regular file."
            )
        }
        if type != mode_t(S_IFREG) {
            throw BridgeStateError.unsafeFile(path: path, role: role, reason: "It is not a regular file.")
        }
        if info.st_uid != geteuid() {
            throw BridgeStateError.unsafeFile(
                path: path,
                role: role,
                reason: "It is owned by UID \(info.st_uid), not UID \(geteuid())."
            )
        }
        if info.st_nlink != 1 {
            throw BridgeStateError.unsafeFile(
                path: path,
                role: role,
                reason: "It has \(info.st_nlink) hard links; exactly one is required."
            )
        }
        if (info.st_mode & 0o7777) != 0o600 {
            throw BridgeStateError.unsafeFile(
                path: path,
                role: role,
                reason: "It has mode \(bridgeModeString(info.st_mode)), but mode 0600 is required."
            )
        }
        return BridgeFileIdentity(info)
    }

    private static func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
    }

    private static func stepErrorCode(_ db: OpaquePointer) -> Int32 {
        let code = sqlite3_errcode(db)
        return code == SQLITE_OK ? SQLITE_CORRUPT : code
    }

    private static func scalar(_ db: OpaquePointer, _ sql: String) throws -> String {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_text(statement, 0) else {
            throw BridgeStateError.sqlite(stepErrorCode(db))
        }
        let value = String(cString: bytes)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw BridgeStateError.sqlite(stepErrorCode(db))
        }
        return value
    }

    private static func count(_ db: OpaquePointer) throws -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM admissions", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) == SQLITE_INTEGER else {
            throw BridgeStateError.sqlite(stepErrorCode(db))
        }
        let value = sqlite3_column_int64(statement, 0)
        guard sqlite3_step(statement) == SQLITE_DONE, value >= 0 else {
            throw BridgeStateError.sqlite(stepErrorCode(db))
        }
        return Int(value)
    }

    private static func removeExpired(_ db: OpaquePointer, nowMs: Int64) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM admissions WHERE expires_at_ms <= ?", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_int64(statement, 1, nowMs) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_DONE else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
    }

    private static func exists(_ db: OpaquePointer, digest: Data, requestID: String) throws -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM admissions WHERE digest=? OR request_id=?", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
        defer { sqlite3_finalize(statement) }
        let boundDigest = digest.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), transient)
        }
        guard boundDigest == SQLITE_OK,
              sqlite3_bind_text(statement, 2, requestID, -1, transient) == SQLITE_OK else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW || result == SQLITE_DONE else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
        return result == SQLITE_ROW
    }

    private static func insert(
        _ db: OpaquePointer,
        digest: Data,
        request: BridgeRequest,
        admittedAtMs: Int64,
        expiresAtMs: Int64
    ) throws {
        var statement: OpaquePointer?
        let sql = "INSERT INTO admissions(digest,request_id,operation,admitted_at_ms,expires_at_ms) VALUES(?,?,?,?,?)"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
        defer { sqlite3_finalize(statement) }
        let boundDigest = digest.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), transient)
        }
        guard boundDigest == SQLITE_OK,
              sqlite3_bind_text(statement, 2, request.requestID, -1, transient) == SQLITE_OK,
              sqlite3_bind_text(statement, 3, request.operation.rawValue, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(statement, 4, admittedAtMs) == SQLITE_OK,
              sqlite3_bind_int64(statement, 5, expiresAtMs) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_DONE else {
            throw BridgeStateError.sqlite(sqlite3_errcode(db))
        }
    }
}

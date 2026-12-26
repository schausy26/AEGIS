import Foundation
import Darwin
import SQLite3

enum ProtectedStateError: Error {
    case unsafePath
    case unsafePermissions
    case unsafeIdentity
    case listenerBusy
    case invalidDatabase
    case recoveryRequired
    case sqlite(Int32)
}

struct FileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

enum StateFiles {
    static func directory(
        _ path: String,
        privateMode: Bool
    ) throws -> FileIdentity {
        var info = stat()

        guard lstat(path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == geteuid()
        else {
            throw ProtectedStateError.unsafePath
        }

        if privateMode && info.st_mode & 0o7777 != 0o700 {
            throw ProtectedStateError.unsafePermissions
        }

        return FileIdentity(info)
    }

    static func validateFile(
        _ info: stat
    ) throws -> FileIdentity {
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == geteuid(),
              info.st_nlink == 1
        else {
            throw ProtectedStateError.unsafePath
        }

        guard info.st_mode & 0o7777 == 0o600 else {
            throw ProtectedStateError.unsafePermissions
        }

        return FileIdentity(info)
    }

    static func file(_ path: String) throws -> FileIdentity {
        var info = stat()

        guard lstat(path, &info) == 0 else {
            throw ProtectedStateError.unsafePath
        }

        return try validateFile(info)
    }

    static func lock(_ path: String) throws -> Int32 {
        let expected = try file(path)

        let fd = Darwin.open(
            path,
            O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        )

        guard fd >= 0 else {
            throw ProtectedStateError.unsafePath
        }

        do {
            var info = stat()

            guard fstat(fd, &info) == 0 else {
                throw ProtectedStateError.unsafePath
            }

            guard try validateFile(info) == expected else {
                throw ProtectedStateError.unsafeIdentity
            }

            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                throw ProtectedStateError.listenerBusy
            }

            guard try file(path) == expected else {
                throw ProtectedStateError.unsafeIdentity
            }

            return fd

        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    static func requireNoSidecars(_ path: String) throws {
        for suffix in ["-journal", "-wal", "-shm"] {
            var info = stat()

            if lstat(path + suffix, &info) == 0 {
                throw ProtectedStateError.recoveryRequired
            }

            guard errno == ENOENT else {
                throw ProtectedStateError.unsafePath
            }
        }
    }
}

final class ProtectedState {
    private let folder: String
    private let ledgerPath: String
    private let lockPath: String
    private let folderIdentity: FileIdentity
    private let ledgerIdentity: FileIdentity
    private let lockIdentity: FileIdentity
    private let lockFD: Int32
    private let db: OpaquePointer
    private let mutex = NSLock()

    init(folder: String) throws {
        let parent = URL(fileURLWithPath: folder)
            .deletingLastPathComponent().path

        _ = try StateFiles.directory(parent, privateMode: false)

        let folderID = try StateFiles.directory(
            folder, privateMode: true
        )

        let ledger = folder + "/replay.sqlite3"
        let lock = folder + "/listener.lock"

        let fd = try StateFiles.lock(lock)
        var retainLock = false

        defer {
            if !retainLock {
                Darwin.close(fd)
            }
        }

        var lockInfo = stat()

        guard fstat(fd, &lockInfo) == 0 else {
            throw ProtectedStateError.unsafePath
        }

        let lockID = try StateFiles.validateFile(lockInfo)
        let ledgerID = try StateFiles.file(ledger)

        try StateFiles.requireNoSidecars(ledger)

        var handle: OpaquePointer?

        let result = sqlite3_open_v2(
            ledger,
            &handle,
            SQLITE_OPEN_READWRITE |
            SQLITE_OPEN_FULLMUTEX |
            SQLITE_OPEN_NOFOLLOW,
            nil
        )

        guard result == SQLITE_OK, let handle = handle else {
            if let handle = handle {
                sqlite3_close(handle)
            }
            throw ProtectedStateError.sqlite(result)
        }

        do {
            guard try StateFiles.file(ledger) == ledgerID else {
                throw ProtectedStateError.unsafeIdentity
            }

            guard sqlite3_busy_timeout(handle, 1000) == SQLITE_OK
            else {
                throw ProtectedStateError.invalidDatabase
            }

            try Self.execute(handle, "PRAGMA trusted_schema=OFF")

            guard try Self.scalar(handle, "PRAGMA journal_mode") == "delete",
                  try Self.scalar(handle, "PRAGMA quick_check(1)") == "ok"
            else {
                throw ProtectedStateError.invalidDatabase
            }

            try Self.execute(handle, "PRAGMA synchronous=FULL")
            try Self.execute(handle, "PRAGMA fullfsync=ON")

            let tableCheck = """
            SELECT COUNT(*) FROM sqlite_master
            WHERE type='table' AND name='consumed'
            """

            let columnCheck = """
            SELECT COUNT(*) FROM pragma_table_info('consumed')
            WHERE name='digest' AND upper(type)='BLOB' AND pk=1
            """

            let triggerCheck = """
            SELECT COUNT(*) FROM sqlite_master WHERE type='trigger'
            """

            let digestCheck = """
            SELECT COUNT(*) FROM consumed
            WHERE typeof(digest) != 'blob' OR length(digest) != 32
            """

            guard try Self.scalar(handle, tableCheck) == "1",
                  try Self.scalar(handle, columnCheck) == "1",
                  try Self.scalar(
                    handle,
                    "SELECT COUNT(*) FROM pragma_table_info('consumed')"
                  ) == "1",
                  try Self.scalar(handle, triggerCheck) == "0",
                  try Self.scalar(handle, digestCheck) == "0",
                  let entries = Int(try Self.scalar(
                    handle, "SELECT COUNT(*) FROM consumed"
                  )),
                  entries <= ReplayLedger.maximumEntries
            else {
                throw ProtectedStateError.invalidDatabase
            }

        } catch {
            sqlite3_close(handle)
            throw error
        }

        self.folder = folder
        self.ledgerPath = ledger
        self.lockPath = lock
        self.folderIdentity = folderID
        self.ledgerIdentity = ledgerID
        self.lockIdentity = lockID
        self.lockFD = fd
        self.db = handle
        retainLock = true
    }

    deinit {
        sqlite3_close(db)
        Darwin.close(lockFD)
    }

    private static func execute(
        _ db: OpaquePointer,
        _ sql: String
    ) throws {
        let result = sqlite3_exec(db, sql, nil, nil, nil)

        guard result == SQLITE_OK else {
            throw ProtectedStateError.sqlite(result)
        }
    }

    private static func scalar(
        _ db: OpaquePointer,
        _ sql: String
    ) throws -> String {
        var statement: OpaquePointer?

        let result = sqlite3_prepare_v2(
            db, sql, -1, &statement, nil
        )

        guard result == SQLITE_OK, let statement = statement else {
            throw ProtectedStateError.sqlite(result)
        }

        defer { sqlite3_finalize(statement) }

        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_text(statement, 0)
        else {
            throw ProtectedStateError.invalidDatabase
        }

        let value = String(cString: bytes)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProtectedStateError.invalidDatabase
        }

        return value
    }

    func verifyIdentity() throws {
        guard try StateFiles.directory(
            folder, privateMode: true
        ) == folderIdentity,
              try StateFiles.file(ledgerPath) == ledgerIdentity,
              try StateFiles.file(lockPath) == lockIdentity
        else {
            throw ProtectedStateError.unsafeIdentity
        }
    }

    func admit(guid: String) throws -> Bool {
        mutex.lock()
        defer { mutex.unlock() }
        try verifyIdentity()
        return try ReplayLedger.admit(db, guid: guid)
    }
}

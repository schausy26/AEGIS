import Foundation
import Darwin
import SQLite3

/// No arbitrary UI/IPC paths: the path argument exists to permit isolated tests.
enum ProbeOutcome: Equatable {
    case success
    case fileUnavailable(Int32)
    case notRegular
    case sqliteFailure(Int32)
}

enum ProbeCore {
    static func allowedAccount(uid: uid_t, username: String) -> Bool {
        uid == 502 && username == "AEGISaegis"
    }

    /// Open read-only, prepare a metadata-only pragma, and never return its value.
    static func checkSQLite(at path: String) -> ProbeOutcome {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .fileUnavailable(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .notRegular }
        var db: OpaquePointer?
        let openCode = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        defer { if let db { sqlite3_close(db) } }
        guard openCode == SQLITE_OK, let db else { return .sqliteFailure(openCode) }
        sqlite3_busy_timeout(db, 1_000)
        var statement: OpaquePointer?
        let prepareCode = sqlite3_prepare_v2(db, "PRAGMA schema_version", -1, &statement, nil)
        defer { if let statement { sqlite3_finalize(statement) } }
        guard prepareCode == SQLITE_OK, let statement else { return .sqliteFailure(prepareCode) }
        let stepCode = sqlite3_step(statement)
        guard stepCode == SQLITE_ROW else { return .sqliteFailure(stepCode) }
        return .success
    }
}

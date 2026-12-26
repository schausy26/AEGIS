import Foundation
import SQLite3

/// Isolated persistence experiment; it does not authenticate or authorize callers.
/// Not wired to IPC or any action. Only use a test-owned database path.
final class AdmissionLedger {
    enum LedgerError: Error { case database, invalid, replay }
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let db else { if db != nil { sqlite3_close(db) }; throw LedgerError.database }
        sqlite3_busy_timeout(db, 1_000)
        guard sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS admissions (nonce TEXT PRIMARY KEY, action TEXT NOT NULL); CREATE TABLE IF NOT EXISTS audit (id INTEGER PRIMARY KEY, event TEXT NOT NULL, nonce TEXT NOT NULL);", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db); self.db = nil; throw LedgerError.database
        }
    }

    deinit { if let db { sqlite3_close(db) } }

    func admit(nonce: String, action: String) throws {
        guard nonce.utf8.count == 32,
              nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              action == "press_fixture_button" else { throw LedgerError.invalid }
        lock.lock(); defer { lock.unlock() }
        guard let db, sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw LedgerError.database }
        do {
            let result = try execute("INSERT OR IGNORE INTO admissions(nonce,action) VALUES(?,?)", nonce, action)
            guard result == 1 else { throw LedgerError.replay }
            _ = try execute("INSERT INTO audit(event,nonce) VALUES(?,?)", "admitted", nonce)
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw LedgerError.database }
        } catch {
            _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private func execute(_ sql: String, _ first: String, _ second: String) throws -> Int32 {
        guard let db else { throw LedgerError.database }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw LedgerError.database }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, first, -1, transient) == SQLITE_OK,
              sqlite3_bind_text(stmt, 2, second, -1, transient) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw LedgerError.database }
        return sqlite3_changes(db)
    }

    #if LEDGER_TESTS
    func failAuditForTesting() throws {
        guard let db, sqlite3_exec(db, "CREATE TRIGGER fail_audit BEFORE INSERT ON audit BEGIN SELECT RAISE(ABORT, 'test'); END;", nil, nil, nil) == SQLITE_OK else { throw LedgerError.database }
    }
    #endif
}

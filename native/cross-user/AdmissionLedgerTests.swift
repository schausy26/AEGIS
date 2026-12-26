import Foundation
import SQLite3

@main struct AdmissionLedgerTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aegis-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("ledger.sqlite").path
        let first = String(repeating: "a", count: 32)
        do {
            let ledger = try AdmissionLedger(path: path)
            try ledger.admit(nonce: first, action: "press_fixture_button")
            do { try ledger.admit(nonce: first, action: "press_fixture_button"); fatalError("replay accepted") } catch AdmissionLedger.LedgerError.replay {}
            do { try ledger.admit(nonce: String(repeating: "b", count: 32), action: "shell"); fatalError("unknown action accepted") } catch AdmissionLedger.LedgerError.invalid {}
        }
        do {
            let ledger = try AdmissionLedger(path: path)
            do { try ledger.admit(nonce: first, action: "press_fixture_button"); fatalError("restart replay accepted") } catch AdmissionLedger.LedgerError.replay {}
            try ledger.failAuditForTesting()
            do { try ledger.admit(nonce: String(repeating: "c", count: 32), action: "press_fixture_button"); fatalError("failed audit accepted") } catch AdmissionLedger.LedgerError.database {}
        }
        // The trigger still fails; replay would instead indicate a consumed nonce.
        let inspect = try AdmissionLedger(path: path)
        do { try inspect.admit(nonce: String(repeating: "c", count: 32), action: "press_fixture_button"); fatalError("audit failure accepted") } catch AdmissionLedger.LedgerError.database {}
        var raw: OpaquePointer?
        precondition(sqlite3_open_v2(path, &raw, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        var query: OpaquePointer?
        precondition(sqlite3_prepare_v2(raw, "SELECT (SELECT COUNT(*) FROM admissions), (SELECT COUNT(*) FROM audit)", -1, &query, nil) == SQLITE_OK)
        precondition(sqlite3_step(query) == SQLITE_ROW && sqlite3_column_int(query, 0) == 1 && sqlite3_column_int(query, 1) == 1)
        sqlite3_finalize(query); sqlite3_close(raw)
        let concurrentPath = directory.appendingPathComponent("concurrent.sqlite").path
        let a = try AdmissionLedger(path: concurrentPath)
        let b = try AdmissionLedger(path: concurrentPath)
        let resultLock = NSLock(); let group = DispatchGroup()
        var successCount = 0; var replayCount = 0
        for ledger in [a, b] {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                do {
                    try ledger.admit(nonce: String(repeating: "d", count: 32), action: "press_fixture_button")
                    resultLock.lock(); successCount += 1; resultLock.unlock()
                } catch AdmissionLedger.LedgerError.replay {
                    resultLock.lock(); replayCount += 1; resultLock.unlock()
                } catch { fatalError("unexpected database failure: \(error)") }
            }
        }
        group.wait()
        precondition(successCount == 1 && replayCount == 1)
        print("SQLite admission replay and audit rollback checks passed")
    }
}

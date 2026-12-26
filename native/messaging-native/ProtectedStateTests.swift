import Foundation
import Darwin
import SQLite3

@main
struct ProtectedStateTests {
    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.path
        guard let resolved = realpath(base, nil) else {
            fatalError("Cannot resolve temporary directory")
        }
        let folder = String(cString: resolved) + "/" + UUID().uuidString
        free(resolved)

        try fm.createDirectory(
            atPath: folder,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )

        defer {
            try? fm.removeItem(atPath: folder)
        }

        let lock = folder + "/listener.lock"
        let ledger = folder + "/replay.sqlite3"

        precondition(fm.createFile(
            atPath: lock,
            contents: Data(),
            attributes: [.posixPermissions: 0o600]
        ))

        var db: OpaquePointer?
        precondition(sqlite3_open(ledger, &db) == SQLITE_OK)

        precondition(sqlite3_exec(
            db,
            "CREATE TABLE consumed (digest BLOB PRIMARY KEY)",
            nil, nil, nil
        ) == SQLITE_OK)

        precondition(sqlite3_close(db) == SQLITE_OK)
        precondition(chmod(ledger, 0o600) == 0)

        func rejects(
            _ label: String,
            _ action: () throws -> Void
        ) {
            do {
                try action()
                fatalError("FAILED: " + label)
            } catch {
                print("PASS: " + label)
            }
        }

        var state: ProtectedState? = try ProtectedState(
            folder: folder
        )

        let first = try state!.admit(guid: "synthetic-guid")
        precondition(first)
        print("PASS: Protected ledger admission")

        rejects("Concurrent listener rejected") {
            _ = try ProtectedState(folder: folder)
        }

        state = nil
        state = try ProtectedState(folder: folder)

        let duplicate = try state!.admit(guid: "synthetic-guid")
        precondition(!duplicate)
        print("PASS: Persistent replay rejected")

        state = nil

        precondition(chmod(ledger, 0o644) == 0)

        rejects("Unsafe ledger permissions rejected") {
            _ = try ProtectedState(folder: folder)
        }

        precondition(chmod(ledger, 0o600) == 0)
        precondition(chmod(folder, 0o755) == 0)

        rejects("Unsafe folder permissions rejected") {
            _ = try ProtectedState(folder: folder)
        }

        precondition(chmod(folder, 0o700) == 0)

        try fm.moveItem(atPath: lock, toPath: lock + ".original")

        try fm.createSymbolicLink(
            atPath: lock,
            withDestinationPath: lock + ".original"
        )

        rejects("Symbolic-link lock rejected") {
            _ = try ProtectedState(folder: folder)
        }

        try fm.removeItem(atPath: lock)
        try fm.moveItem(atPath: lock + ".original", toPath: lock)

        precondition(fm.createFile(
            atPath: ledger + "-journal",
            contents: Data(),
            attributes: [.posixPermissions: 0o600]
        ))

        rejects("Unexpected recovery file rejected") {
            _ = try ProtectedState(folder: folder)
        }

        try fm.removeItem(atPath: ledger + "-journal")

        var memory: OpaquePointer?
        precondition(sqlite3_open(":memory:", &memory) == SQLITE_OK)
        defer { sqlite3_close(memory) }

        precondition(sqlite3_exec(
            memory,
            "CREATE TABLE consumed (digest BLOB PRIMARY KEY)",
            nil, nil, nil
        ) == SQLITE_OK)

        let fill = """
        WITH RECURSIVE n(x) AS (
            SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<100000
        )
        INSERT INTO consumed
        SELECT CAST(printf('%032d',x) AS BLOB) FROM n
        """

        precondition(sqlite3_exec(
            memory, fill, nil, nil, nil
        ) == SQLITE_OK)

        do {
            _ = try ReplayLedger.admit(
                memory!, guid: "over-capacity"
            )
            fatalError("Capacity limit not enforced")
        } catch ReplayLedgerError.ledgerFull {
            precondition(sqlite3_get_autocommit(memory) != 0)
            print("PASS: 100000-entry capacity limit enforced")
        }

        print("All 8 protected-state tests passed.")
    }
}

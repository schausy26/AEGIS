import Foundation
import SQLite3
import CryptoKit

@main
struct ReplayLedgerTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )

        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let path = directory.appendingPathComponent("ledger.db").path

        func openDB() -> OpaquePointer {
            var db: OpaquePointer?
            precondition(sqlite3_open(path, &db) == SQLITE_OK)
            return db!
        }

        var db = openDB()

        precondition(sqlite3_exec(
            db,
            "CREATE TABLE consumed (digest BLOB PRIMARY KEY)",
            nil, nil, nil
        ) == SQLITE_OK)

        let first = try ReplayLedger.admit(db, guid: "test-guid-1")
        precondition(first)
        print("PASS: First admission")

        let duplicate = try ReplayLedger.admit(db, guid: "test-guid-1")
        precondition(!duplicate)
        print("PASS: Duplicate rejected")

        let second = try ReplayLedger.admit(db, guid: "test-guid-2")
        precondition(second)
        print("PASS: Distinct identifier accepted")

        precondition(sqlite3_close(db) == SQLITE_OK)
        db = openDB()

        let restarted = try ReplayLedger.admit(db, guid: "test-guid-1")
        precondition(!restarted)
        print("PASS: Replay rejected after database reopen")

        do {
            _ = try ReplayLedger.admit(db, guid: "")
            fatalError("Empty GUID accepted")
        } catch ReplayLedgerError.invalidGUID {
            print("PASS: Invalid identifier rejected")
        }

        var statement: OpaquePointer?

        precondition(sqlite3_prepare_v2(
            db, "SELECT digest FROM consumed",
            -1, &statement, nil
        ) == SQLITE_OK)

        var stored = Set<Data>()

        while sqlite3_step(statement) == SQLITE_ROW {
            precondition(sqlite3_column_type(statement, 0) == SQLITE_BLOB)
            precondition(sqlite3_column_bytes(statement, 0) == 32)

            stored.insert(Data(
                bytes: sqlite3_column_blob(statement, 0)!,
                count: 32
            ))
        }

        sqlite3_finalize(statement)

        let expected = Set(["test-guid-1", "test-guid-2"].map {
            Data(SHA256.hash(data: Data($0.utf8)))
        })

        precondition(stored == expected)
        print("PASS: Only SHA-256 digests stored")

        precondition(sqlite3_exec(
            db, "DROP TABLE consumed",
            nil, nil, nil
        ) == SQLITE_OK)

        do {
            _ = try ReplayLedger.admit(db, guid: "test-guid-3")
            fatalError("Missing table accepted")
        } catch ReplayLedgerError.sqlite(_) {
            precondition(sqlite3_get_autocommit(db) != 0)
            print("PASS: Database failure rejected and rolled back")
        }

        precondition(sqlite3_close(db) == SQLITE_OK)

        print("All 7 native replay ledger tests passed.")
    }
}

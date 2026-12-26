import Foundation
import CryptoKit
import SQLite3

enum ReplayLedgerError: Error {
    case sqlite(Int32)
    case invalidGUID
    case invalidCount
    case ledgerFull
    case transactionAlreadyActive
}

enum ReplayLedger {
    static let maximumEntries = 100_000

    private static func execute(
        _ db: OpaquePointer,
        _ sql: String
    ) throws {
        let result = sqlite3_exec(db, sql, nil, nil, nil)

        guard result == SQLITE_OK else {
            throw ReplayLedgerError.sqlite(result)
        }
    }

    private static func digestStatement(
        _ db: OpaquePointer,
        _ sql: String,
        _ digest: Data
    ) throws -> Int32 {
        var statement: OpaquePointer?

        let prepared = sqlite3_prepare_v2(
            db, sql, -1, &statement, nil
        )

        guard prepared == SQLITE_OK,
              let statement = statement else {
            throw ReplayLedgerError.sqlite(prepared)
        }

        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(
            -1, to: sqlite3_destructor_type.self
        )

        let bound = digest.withUnsafeBytes {
            (bytes: UnsafeRawBufferPointer) in
            sqlite3_bind_blob(
                statement, 1, bytes.baseAddress,
                Int32(bytes.count), transient
            )
        }

        guard bound == SQLITE_OK else {
            throw ReplayLedgerError.sqlite(bound)
        }

        let result = sqlite3_step(statement)

        guard result == SQLITE_ROW || result == SQLITE_DONE else {
            throw ReplayLedgerError.sqlite(result)
        }

        return result
    }

    private static func count(
        _ db: OpaquePointer
    ) throws -> Int64 {
        var statement: OpaquePointer?

        let prepared = sqlite3_prepare_v2(
            db, "SELECT COUNT(*) FROM consumed",
            -1, &statement, nil
        )

        guard prepared == SQLITE_OK,
              let statement = statement else {
            throw ReplayLedgerError.sqlite(prepared)
        }

        defer { sqlite3_finalize(statement) }

        let result = sqlite3_step(statement)

        guard result == SQLITE_ROW else {
            throw ReplayLedgerError.sqlite(result)
        }

        let value = sqlite3_column_int64(statement, 0)

        guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER,
              value >= 0 else {
            throw ReplayLedgerError.invalidCount
        }

        return value
    }

    static func admit(
        _ db: OpaquePointer,
        guid: String
    ) throws -> Bool {
        guard (1...256).contains(guid.utf8.count),
              guid.utf8.allSatisfy({ (32...126).contains($0) })
        else {
            throw ReplayLedgerError.invalidGUID
        }

        guard sqlite3_get_autocommit(db) != 0 else {
            throw ReplayLedgerError.transactionAlreadyActive
        }

        let digest = Data(
            SHA256.hash(data: Data(guid.utf8))
        )

        try execute(db, "BEGIN IMMEDIATE")

        do {
            let existing = try digestStatement(
                db,
                "SELECT 1 FROM consumed WHERE digest=?",
                digest
            )

            if existing == SQLITE_ROW {
                try execute(db, "ROLLBACK")
                return false
            }

            guard try count(db) < Int64(maximumEntries) else {
                throw ReplayLedgerError.ledgerFull
            }

            let inserted = try digestStatement(
                db,
                "INSERT INTO consumed(digest) VALUES (?)",
                digest
            )

            guard inserted == SQLITE_DONE else {
                throw ReplayLedgerError.sqlite(inserted)
            }

            try execute(db, "COMMIT")
            return true

        } catch {
            if sqlite3_get_autocommit(db) == 0 {
                try execute(db, "ROLLBACK")
            }
            throw error
        }
    }
}

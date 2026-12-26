import Foundation
import SQLite3

enum MessageReaderError: Error {
    case sqlite(Int32)
    case invalidCursor
    case invalidSender
    case invalidOrdering
}

final class MessageReader {
    private let db: OpaquePointer

    init(path: String) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(
            path,
            &handle,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX,
            nil
        )

        guard result == SQLITE_OK, let handle = handle else {
            if let handle = handle {
                sqlite3_close(handle)
            }
            throw MessageReaderError.sqlite(result)
        }

        let timeout = sqlite3_busy_timeout(handle, 1000)
        guard timeout == SQLITE_OK else {
            sqlite3_close(handle)
            throw MessageReaderError.sqlite(timeout)
        }

        db = handle
    }

    deinit {
        sqlite3_close(db)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(
            db, sql, -1, &statement, nil
        )

        guard result == SQLITE_OK, let statement = statement else {
            throw MessageReaderError.sqlite(result)
        }

        return statement
    }

    private func text(
        _ statement: OpaquePointer,
        _ column: Int32
    ) -> String? {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
              let bytes = sqlite3_column_text(statement, column)
        else {
            return nil
        }

        let length = Int(sqlite3_column_bytes(statement, column))
        guard length <= 1024 else { return nil }

        return String(
            bytes: UnsafeBufferPointer(start: bytes, count: length),
            encoding: .utf8
        )
    }

    private func integer(
        _ statement: OpaquePointer,
        _ column: Int32
    ) -> Int? {
        guard sqlite3_column_type(statement, column) == SQLITE_INTEGER
        else {
            return nil
        }

        return Int(exactly: sqlite3_column_int64(statement, column))
    }

    func initialCursor() throws -> Int64 {
        let statement = try prepare(
            "SELECT COALESCE(MAX(ROWID), 0) FROM message"
        )
        defer { sqlite3_finalize(statement) }

        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else {
            throw MessageReaderError.sqlite(result)
        }

        let cursor = sqlite3_column_int64(statement, 0)

        guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER,
              cursor >= 0 else {
            throw MessageReaderError.invalidCursor
        }

        return cursor
    }

    private static let pollSQL = """
        SELECT m.ROWID, m.guid, h.id, m.service, m.is_from_me,
          (SELECT COUNT(*) FROM chat_message_join cm2
           WHERE cm2.message_id=m.ROWID),
          (SELECT COUNT(*) FROM chat_handle_join ch
           WHERE ch.chat_id=c.ROWID),
          c.chat_identifier,
          CASE WHEN typeof(m.text) = 'text'
            AND m.text = 'AEGIS PING' COLLATE BINARY
            THEN m.text ELSE NULL END
        FROM message m
        JOIN handle h ON h.ROWID=m.handle_id
        JOIN chat_message_join cm ON cm.message_id=m.ROWID
        JOIN chat c ON c.ROWID=cm.chat_id
        WHERE m.ROWID > ? AND h.id = ? COLLATE BINARY
          AND m.is_from_me = 0 AND m.service = 'iMessage'
          AND EXISTS (
            SELECT 1 FROM chat_handle_join ch2
            WHERE ch2.chat_id=c.ROWID
              AND ch2.handle_id=h.ROWID
          )
        ORDER BY m.ROWID ASC LIMIT 32
        """

    /// Preparing the actual listener statement checks the private schema
    /// without binding a sender or stepping the statement.
    func verifySchema() throws {
        sqlite3_finalize(try prepare(Self.pollSQL))
    }

    func poll(
        after cursor: Int64,
        approvedSender: String
    ) throws -> [(Int64, MessageCandidate)] {
        guard cursor >= 0 else {
            throw MessageReaderError.invalidCursor
        }

        guard MessagePolicy.validSender(approvedSender) else {
            throw MessageReaderError.invalidSender
        }

        let statement = try prepare(Self.pollSQL)
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(
            -1, to: sqlite3_destructor_type.self
        )

        let cursorResult = sqlite3_bind_int64(statement, 1, cursor)
        guard cursorResult == SQLITE_OK else {
            throw MessageReaderError.sqlite(cursorResult)
        }

        let senderResult = approvedSender.withCString {
            sqlite3_bind_text(statement, 2, $0, -1, transient)
        }

        guard senderResult == SQLITE_OK else {
            throw MessageReaderError.sqlite(senderResult)
        }

        var rows: [(Int64, MessageCandidate)] = []
        var previous = cursor

        while true {
            let result = sqlite3_step(statement)

            if result == SQLITE_DONE { break }

            guard result == SQLITE_ROW else {
                throw MessageReaderError.sqlite(result)
            }

            let rowid = sqlite3_column_int64(statement, 0)

            guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER,
                  rowid > previous else {
                throw MessageReaderError.invalidOrdering
            }

            previous = rowid

            let candidate = MessageCandidate(
                guid: text(statement, 1),
                sender: text(statement, 2),
                service: text(statement, 3),
                fromMe: integer(statement, 4),
                chatCount: integer(statement, 5),
                participantCount: integer(statement, 6),
                chatIdentifier: text(statement, 7),
                participantMatches: true,
                body: text(statement, 8)
            )

            rows.append((rowid, candidate))
        }

        return rows
    }
}

import Foundation
import SQLite3

@main
struct MessageReaderTests {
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

        let path = directory.appendingPathComponent("test.db").path
        var db: OpaquePointer?

        precondition(sqlite3_open(path, &db) == SQLITE_OK)

        let sql = """
        CREATE TABLE handle (id TEXT);
        CREATE TABLE message (
            guid TEXT,
            handle_id INTEGER,
            service TEXT,
            is_from_me INTEGER,
            text TEXT
        );
        CREATE TABLE chat (chat_identifier TEXT);
        CREATE TABLE chat_message_join (
            chat_id INTEGER,
            message_id INTEGER
        );
        CREATE TABLE chat_handle_join (
            chat_id INTEGER,
            handle_id INTEGER
        );

        INSERT INTO handle VALUES ('+16125550123');
        INSERT INTO handle VALUES ('+16125550124');

        INSERT INTO chat VALUES ('+16125550123');
        INSERT INTO chat VALUES ('+16125550124');
        INSERT INTO chat VALUES ('group-test');

        INSERT INTO chat_handle_join VALUES (1,1),(2,2),(3,1),(3,2);

        INSERT INTO message VALUES
            ('old',1,'iMessage',0,'AEGIS PING'),
            ('valid',1,'iMessage',0,'AEGIS PING'),
            ('unknown',2,'iMessage',0,'AEGIS PING'),
            ('outgoing',1,'iMessage',1,'AEGIS PING'),
            ('sms',1,'SMS',0,'AEGIS PING'),
            ('wrong-body',1,'iMessage',0,'AEGIS PING '),
            ('group',1,'iMessage',0,'AEGIS PING');

        INSERT INTO chat_message_join VALUES
            (1,1),(1,2),(2,3),(1,4),(1,5),(1,6),(3,7);
        """

        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(db) == SQLITE_OK)

        let original = try Data(contentsOf: URL(fileURLWithPath: path))
        let reader = try MessageReader(path: path)
        let sender = "+16125550123"

        try reader.verifySchema()
        print("PASS: Listener statement prepared without binding or stepping")

        let incompatible = directory.appendingPathComponent("incompatible.db")
        try original.write(to: incompatible)
        precondition(sqlite3_open(incompatible.path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, "ALTER TABLE handle RENAME COLUMN id TO unexpected", nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(db) == SQLITE_OK)
        do {
            try MessageReader(path: incompatible.path).verifySchema()
            preconditionFailure("schema validation accepted a missing column")
        } catch MessageReaderError.sqlite(SQLITE_ERROR) {}
        print("PASS: Incompatible schema rejected")

        let cursor = try reader.initialCursor()
        precondition(cursor == 7)
        print("PASS: Initial cursor")

        let rows = try reader.poll(
            after: 1,
            approvedSender: sender
        )

        precondition(rows.map { $0.0 } == [2,6,7])
        print("PASS: Sender, service and direction filtering")

        let accepted = rows.filter {
            MessagePolicy.accepts($0.1, approvedSender: sender)
        }

        precondition(accepted.count == 1)
        precondition(accepted.first?.0 == 2)
        print("PASS: Exact authorized ping")

        precondition(rows[1].1.body == nil)
        print("PASS: Unrelated message body excluded")

        precondition(rows[2].1.participantCount == 2)
        print("PASS: Group chat rejected by policy")

        let empty = try reader.poll(
            after: cursor,
            approvedSender: sender
        )

        precondition(empty.isEmpty)
        print("PASS: Historical messages skipped")

        let current = try Data(contentsOf: URL(fileURLWithPath: path))
        precondition(original == current)
        print("PASS: Database unchanged")

        print("All 9 native SQLite reader tests passed.")
    }
}

import Foundation
import Darwin
import SQLite3

enum SyntheticFailure: Error {
    case reply
}

@main
struct ListenerCoreTests {
    static func main() throws {
        let fm = FileManager.default

        guard let resolved = realpath(
            fm.temporaryDirectory.path, nil
        ) else {
            fatalError("Temporary directory unavailable")
        }

        let folder = String(cString: resolved)
            + "/" + UUID().uuidString

        free(resolved)

        try fm.createDirectory(
            atPath: folder,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )

        defer { try? fm.removeItem(atPath: folder) }

        let sender = "+16125550123"
        let config = folder + "/sender.conf"
        let ledger = folder + "/replay.sqlite3"
        let messages = folder + "/messages.db"

        precondition(fm.createFile(
            atPath: config,
            contents: Data((sender + "\n").utf8),
            attributes: [.posixPermissions: 0o600]
        ))

        let configured = try SenderConfiguration.load(
            path: config
        )

        precondition(configured == sender)
        print("PASS: Protected sender configuration")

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

        precondition(chmod(config, 0o644) == 0)

        rejects("Unsafe configuration permissions") {
            _ = try SenderConfiguration.load(path: config)
        }

        precondition(chmod(config, 0o600) == 0)

        try Data("invalid\n".utf8).write(
            to: URL(fileURLWithPath: config)
        )

        rejects("Malformed sender rejected") {
            _ = try SenderConfiguration.load(path: config)
        }

        precondition(fm.createFile(
            atPath: folder + "/listener.lock",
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

        precondition(sqlite3_open(messages, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        func execute(_ sql: String) {
            precondition(sqlite3_exec(
                db, sql, nil, nil, nil
            ) == SQLITE_OK)
        }

        execute("""
        CREATE TABLE handle (id TEXT);
        CREATE TABLE message (
            guid TEXT, handle_id INTEGER,
            service TEXT, is_from_me INTEGER, text TEXT
        );
        CREATE TABLE chat (chat_identifier TEXT);
        CREATE TABLE chat_message_join (
            chat_id INTEGER, message_id INTEGER
        );
        CREATE TABLE chat_handle_join (
            chat_id INTEGER, handle_id INTEGER
        );
        INSERT INTO handle VALUES ('+16125550123');
        INSERT INTO chat VALUES ('+16125550123');
        INSERT INTO chat_handle_join VALUES (1,1);
        """)

        func insert(_ guid: String) {
            execute("""
            INSERT INTO message VALUES
                ('\(guid)',1,'iMessage',0,'AEGIS PING');
            INSERT INTO chat_message_join
                VALUES (1,last_insert_rowid());
            """)
        }

        insert("historical")

        let state = try ProtectedState(folder: folder)
        let source = try CheckedMessageSource(path: messages)

        let listener = try ListenerCore(
            source: source,
            state: state,
            sender: sender
        )

        var replies = 0

        func tick(_ time: UInt64) throws -> PollResult {
            try listener.tick(now: time) {
                replies += 1
            }
        }

        let initial = try tick(0)
        precondition(initial == .idle && replies == 0)
        print("PASS: Historical commands skipped")

        insert("new-ping")

        let first = try tick(1_000_000_000)
        precondition(first == .replied && replies == 1)
        print("PASS: Authorized new ping processed")

        insert("new-ping")
        insert("second-ping")

        let cooldown = try tick(2_000_000_000)
        precondition(cooldown == .cooldown && replies == 1)
        print("PASS: Reply rate limit enforced")

        let second = try tick(6_000_000_000)
        precondition(second == .replied && replies == 2)
        print("PASS: Duplicate skipped; distinct ping processed")

        insert("failed-reply")

        do {
            _ = try listener.tick(now: 11_000_000_000) {
                throw SyntheticFailure.reply
            }

            fatalError("Reply failure was ignored")
        } catch SyntheticFailure.reply {
            let admitted = try state.admit(
                guid: "failed-reply"
            )

            precondition(!admitted)
            print("PASS: Failed reply remains consumed")
        }

        rejects("Listener stops after reply failure") {
            _ = try tick(20_000_000_000)
        }

        try fm.moveItem(
            atPath: messages,
            toPath: messages + ".original"
        )

        try fm.copyItem(
            atPath: messages + ".original",
            toPath: messages
        )

        rejects("Database replacement detected") {
            try source.verify()
        }

        print("All 10 listener integration tests passed.")
    }
}

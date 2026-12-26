import Foundation
import Darwin
import SQLite3

@main struct ProbeTests {
    static func main() throws {
        precondition(ProbeCore.allowedAccount(uid: 502, username: "AEGISaegis"))
        precondition(!ProbeCore.allowedAccount(uid: 501, username: "AEGISaegis"))
        precondition(!ProbeCore.allowedAccount(uid: 502, username: "other"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aegis-native-probe-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("synthetic.sqlite")
        var db: OpaquePointer?
        precondition(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, "CREATE TABLE synthetic(value TEXT); INSERT INTO synthetic VALUES('fixture');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: dbURL)
        precondition(ProbeCore.checkSQLite(at: dbURL.path) == .success)
        let after = try Data(contentsOf: dbURL)
        precondition(after == before)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dbURL)
        precondition(ProbeCore.checkSQLite(at: link.path) == .notRegular)
        let missing = root.appendingPathComponent("missing")
        if case .fileUnavailable = ProbeCore.checkSQLite(at: missing.path) {} else { preconditionFailure("missing target accepted") }
        let invalid = root.appendingPathComponent("not-sqlite")
        try Data("not a database".utf8).write(to: invalid)
        if case .sqliteFailure = ProbeCore.checkSQLite(at: invalid.path) {} else { preconditionFailure("invalid target accepted") }
        print("Native probe tests passed: account guard, read-only fixture, missing, symlink, invalid database")
    }
}

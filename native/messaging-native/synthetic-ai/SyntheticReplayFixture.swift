import Darwin
import Foundation
import SQLite3

enum SyntheticReplayFixture {
    static func withLedger(_ test: (URL) throws -> Void) throws {
        let files = FileManager.default
        // SQLite's NOFOLLOW open needs the canonical macOS temporary path.
        guard let base = realpath(files.temporaryDirectory.path, nil) else {
            preconditionFailure("Temporary directory unavailable")
        }
        defer { free(base) }
        let folder = URL(fileURLWithPath: String(cString: base), isDirectory: true)
            .appendingPathComponent("aegis-synthetic-messaging-\(UUID())", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }

        precondition(files.createFile(atPath: folder.appendingPathComponent("listener.lock").path,
                                      contents: Data(), attributes: [.posixPermissions: 0o600]))
        let path = folder.appendingPathComponent("replay.sqlite3").path
        var db: OpaquePointer?
        precondition(sqlite3_open(path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, "CREATE TABLE consumed (digest BLOB PRIMARY KEY)", nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(db) == SQLITE_OK)
        precondition(chmod(path, 0o600) == 0)
        try test(folder)
    }
}

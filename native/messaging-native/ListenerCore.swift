import Foundation
import Darwin

enum ListenerError: Error {
    case invalidConfiguration
    case databaseChanged
    case cursorRegression
    case stopped
}

enum SenderConfiguration {
    static func load(path: String) throws -> String {
        let parent = URL(fileURLWithPath: path)
            .deletingLastPathComponent().path

        let directory = try StateFiles.directory(
            parent, privateMode: true
        )

        let expected = try StateFiles.file(path)

        let fd = Darwin.open(
            path,
            O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        )

        guard fd >= 0 else {
            throw ListenerError.invalidConfiguration
        }

        defer { Darwin.close(fd) }

        var info = stat()

        guard fstat(fd, &info) == 0,
              try StateFiles.validateFile(info) == expected
        else {
            throw ListenerError.invalidConfiguration
        }

        var contents: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 64)

        while true {
            let n = buffer.withUnsafeMutableBytes {
                Darwin.read(fd, $0.baseAddress, $0.count)
            }

            guard n >= 0 else {
                throw ListenerError.invalidConfiguration
            }

            if n == 0 { break }

            contents.append(contentsOf: buffer.prefix(n))

            guard contents.count <= 17 else {
                throw ListenerError.invalidConfiguration
            }
        }

        if contents.last == 10 {
            contents.removeLast()
        }

        guard let value = String(bytes: contents, encoding: .utf8),
              MessagePolicy.validSender(value),
              try StateFiles.file(path) == expected,
              try StateFiles.directory(
                parent, privateMode: true
              ) == directory
        else {
            throw ListenerError.invalidConfiguration
        }

        return value
    }
}

final class CheckedMessageSource {
    private let path: String
    private let identity: FileIdentity
    private let reader: MessageReader

    private static func identify(
        _ path: String
    ) throws -> FileIdentity {
        var info = stat()

        guard lstat(path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == geteuid()
        else {
            throw ListenerError.databaseChanged
        }

        return FileIdentity(info)
    }

    init(path: String) throws {
        let expected = try Self.identify(path)
        let reader = try MessageReader(path: path)

        guard try Self.identify(path) == expected else {
            throw ListenerError.databaseChanged
        }

        self.path = path
        self.identity = expected
        self.reader = reader
    }

    func verify() throws {
        guard try Self.identify(path) == identity else {
            throw ListenerError.databaseChanged
        }
    }

    func verifySchema() throws {
        try verify()
        try reader.verifySchema()
        try verify()
    }

    func initialCursor() throws -> Int64 {
        try verify()
        let cursor = try reader.initialCursor()
        try verify()
        return cursor
    }

    func poll(
        after cursor: Int64,
        sender: String
    ) throws -> [(Int64, MessageCandidate)] {
        guard try initialCursor() >= cursor else {
            throw ListenerError.cursorRegression
        }

        let rows = try reader.poll(
            after: cursor, approvedSender: sender
        )

        try verify()
        return rows
    }
}

enum PollResult: Equatable {
    case idle
    case cooldown
    case replied
}

final class ListenerCore {
    private let source: CheckedMessageSource
    private let state: ProtectedState
    private let sender: String
    private var cursor: Int64
    private var lastAttempt: UInt64?
    private var stopped = false
    private let mutex = NSLock()

    init(
        source: CheckedMessageSource,
        state: ProtectedState,
        sender: String
    ) throws {
        guard MessagePolicy.validSender(sender) else {
            throw ListenerError.invalidConfiguration
        }

        self.source = source
        self.state = state
        self.sender = sender
        self.cursor = try source.initialCursor()
    }

    func tick(
        now: UInt64,
        fixedReply: () throws -> Void
    ) throws -> PollResult {
        mutex.lock()
        defer { mutex.unlock() }

        guard !stopped else {
            throw ListenerError.stopped
        }

        do {
            if let previous = lastAttempt {
                guard now >= previous,
                      now - previous >= 5_000_000_000
                else {
                    return .cooldown
                }
            }

            let rows = try source.poll(
                after: cursor, sender: sender
            )

            for (rowid, candidate) in rows {
                cursor = rowid

                guard MessagePolicy.accepts(
                    candidate,
                    approvedSender: sender
                ), let guid = candidate.guid else {
                    continue
                }

                try source.verify()

                guard try state.admit(guid: guid) else {
                    continue
                }

                lastAttempt = now

                // Admission is committed before the reply.
                // A failed reply must never be retried.
                try fixedReply()

                return .replied
            }

            return .idle

        } catch {
            stopped = true
            throw error
        }
    }
}

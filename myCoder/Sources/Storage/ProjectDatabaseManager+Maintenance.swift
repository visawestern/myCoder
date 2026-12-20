import Foundation
import SQLite
import MyCoderCore

extension ProjectDatabaseManager {
    // MARK: - Maintenance

    /// - Input: нет.
    /// - Output: нет.
    /// - What: выполняет VACUUM.
    /// - Dependencies: `db`.
    package func vacuum() throws {
        try db.execute("VACUUM")
    }

    /// - Input: an open connection, preferably a fresh read-only connection for a project-open probe.
    /// - Output: nothing if the schema can be read; throws the actual SQLite error otherwise.
    /// - What: reads at most one schema row, never scans user tables or claims full integrity.
    /// - Dependencies: `Connection.prepare`, `Statement.failableNext`.
    package static func verifyReadableSchema(on connection: Connection) throws {
        _ = try connection.prepare("SELECT name FROM sqlite_schema LIMIT 1").failableNext()
    }

    /// - Input: нет.
    /// - Output: суммарный размер файлов базы.
    /// - What: складывает размеры файлов через FileManager.
    /// - Dependencies: `FileManager`, `dbPath`.
    package func databaseFileSizeBytes() -> UInt64 {
        /// - Input: URL.
        /// - Output: размер файла в байтах или 0.
        /// - What: читает атрибуты файла.
        /// - Dependencies: `FileManager`.
        func size(_ url: URL) -> UInt64 {
            // -wal/-shm exist only in WAL mode: a missing sidecar is 0 bytes, not an error.
            guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
            let attrs = AppLog.attempt("Read size of \(url.lastPathComponent)") {
                try FileManager.default.attributesOfItem(atPath: url.path)
            }
            return (attrs?[.size] as? UInt64) ?? 0
        }
        // WAL (E21): the main .db file stays at its page size while new writes
        // land in the -wal sidecar, so "real on-disk usage" = db + wal + shm.
        return size(databaseFileURL)
            + size(URL(fileURLWithPath: databaseFileURL.path + "-wal"))
            + size(URL(fileURLWithPath: databaseFileURL.path + "-shm"))
    }

    /// - Input: нет.
    /// - Output: число сессий.
    /// - What: `db.scalar(sessions.count)`.
    /// - Dependencies: `db`, `sessions`.
    package func sessionCount() throws -> Int {
        try db.scalar(sessions.count)
    }

    /// - Input: нет.
    /// - Output: число сообщений.
    /// - What: `db.scalar(messages.count)`.
    /// - Dependencies: `db`, `messages`.
    package func messageCount() throws -> Int {
        try db.scalar(messages.count)
    }

    /// Count messages of one session. Used for tail-paging the history
    /// (newest-N initial load + older pages) without fetching everything.
    /// - Input: `sessionIdValue` — String
    /// - Output: Int
    /// - What: Count messages of one session. Used for tail-paging the history (newest-N initial load + older pages) without fetching everything.
    /// - Dependencies: нет
    package func countMessages(sessionId sessionIdValue: String) throws -> Int {
        touch()
        return try db.scalar(messages.filter(messageSessionId == sessionIdValue).count)
    }

    /// User messages that carry visible text. The chat navigator numbers the
    /// user's own messages, and the numbering must span the whole session —
    /// not only the page that is currently loaded.
    /// - Input: `sessionIdValue` — String
    /// - Output: Int
    /// - What: User messages that carry visible text. The chat navigator numbers the user's own messages, and the numbering must span the whole session — not only the page that is currently loaded.
    /// - Dependencies: нет
    package func countUserMessages(sessionId sessionIdValue: String) throws -> Int {
        touch()
        let query = messages.filter(
            messageSessionId == sessionIdValue &&
            messageRole == "user" &&
            messageContent != ""
        )
        return try db.scalar(query.count)
    }
}

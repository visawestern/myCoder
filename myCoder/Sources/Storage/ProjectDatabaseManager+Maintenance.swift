import Foundation
import SQLite
#if canImport(SQLite3)
import SQLite3
import MyCoderCore
#endif

extension ProjectDatabaseManager {
    // MARK: - Maintenance

    /// - Input: нет.
    /// - Output: нет.
    /// - What: выполняет VACUUM.
    /// - Dependencies: `db`.
    package func vacuum() throws {
        try db.execute("VACUUM")
    }

    /// `PRAGMA integrity_quick_check` — returns nil when the database is intact,
    /// or a description of the corruption otherwise (plan Раздел 8 п.48).
    /// Uses the raw SQLite C API: the SQLite.swift wrapper doesn't surface
    /// PRAGMA result rows, and quick_check returns no rows on a fresh DB.
    /// - Input: нет
    /// - Output: String?
    /// - What: `PRAGMA integrity_quick_check` — returns nil when the database is intact, or a description of the corruption otherwise (plan Раздел 8 п.48). Uses the raw SQLite C API: the SQLite.swift wrapper doesn't surface PRAGMA result rows, and quick_check returns no rows on a fresh DB.
    /// - Dependencies: нет
    package func integrityCheck() throws -> String? {
        try Self.integrityQuickCheck(on: db)
    }

    /// Read-only `PRAGMA integrity_quick_check` against a bare connection.
    /// Used by `ProjectOpenIntegrity.checkOnOpen` so the open-time corruption
    /// probe never routes through `openConnection` (which runs `createSchema()`
    /// + `PRAGMA journal_mode=WAL` and would re-initialize a corrupt/garbage
    /// file, masking the corruption — a data-loss bug). A fresh read-only
    /// connection validates the on-disk file as-is, deterministically and
    /// independently of the connection-pool state.
    /// - Input: `connection` — Connection
    /// - Output: String?
    /// - What: Read-only `PRAGMA integrity_quick_check` against a bare connection. Used by `ProjectOpenIntegrity.checkOnOpen` so the open-time corruption probe never routes through `openConnection` (which runs `createSchema()` + `PRAGMA journal_mode=WAL` and would re-initialize a corrupt/garbage file, masking the corruption — a data-loss bug). A fresh read-only connection validates the on-disk file as-is, deterministically and independently of the connection-pool state.
    /// - Dependencies: `Connection`, `UnsafeMutableRawPointer`, `Unmanaged.passRetained`, `NSMutableString`, `PRAGMA`, `Unmanaged`
    package static func integrityQuickCheck(on connection: Connection) throws -> String? {
        let handle = connection.handle
        let context = UnsafeMutableRawPointer(Unmanaged.passRetained(NSMutableString()).toOpaque())
        let sql = "PRAGMA integrity_quick_check"
        let rc = sqlite3_exec(handle, sql, { ctx, colCount, values, _ in
            let result = Unmanaged<NSMutableString>.fromOpaque(ctx!).takeUnretainedValue()
            var parts: [String] = []
            for i in 0..<Int(colCount) {
                if let c = values![i] { parts.append(String(cString: c)) }
            }
            result.append(parts.joined(separator: ","))
            return 0
        }, context, nil)
        let collected = Unmanaged<NSMutableString>.fromOpaque(context).takeRetainedValue() as String
        guard rc == SQLITE_OK else { return "integrity check failed (rc \(rc))" }
        let trimmed = collected.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "ok" ? nil : trimmed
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

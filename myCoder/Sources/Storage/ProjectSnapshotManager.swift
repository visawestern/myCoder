import Foundation
import Synchronization
import SQLite
import MyCoderCore

package enum SnapshotError: Error, LocalizedError {
    case snapshotNotFound
    case invalidMetadata

    package var errorDescription: String? {
        switch self {
        case .snapshotNotFound: return "Snapshot not found on disk"
        case .invalidMetadata: return "Snapshot metadata is corrupted"
        }
    }
}

/// Per-project file snapshots stored in the project namespace of the SINGLE
/// global database (`~/.mycoder/mycoder.db`).
///
/// Директива владельца 2026-12-13: `<project>/.mycoder/snapshots/` больше не
/// существует. Снимок — одна строка (метаданные + сжатый BLOB), поэтому undo
/// не зависит от файлов рядом с проектом.
package final class ProjectSnapshotManager {
    package let projectPath: String
    private let database: ProjectDatabaseManager
    private let table: String
    private let fileManager = FileManager.default

    package init(projectPath: String) throws {
        let normalized = ChatSession.normalizedPath(projectPath)
        var isDirectory: ObjCBool = false
        guard normalized.hasPrefix("/"),
              fileManager.fileExists(atPath: normalized, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ProjectDatabaseError.projectDirectoryNotFound(normalized)
        }
        self.projectPath = normalized
        self.database = try ProjectDatabaseManager.manager(forProjectPath: normalized)
        self.table = "\(database.tablePrefix)_snapshots"
        try Self.ensureSchema(db: database.db, table: table)
    }

    /// Saves a snapshot of `path` immediately before it is modified.
    /// - Returns: an id that can later be passed to `restoreFromSnapshot`.
    @discardableResult
    /// - Input: `path`, `operation`, `sessionId`.
    /// - Output: id снимка (строка в БД).
    /// - What: сохраняет содержимое файла сжатым BLOB до правки.
    /// - Dependencies: `DatabaseManager` (namespace), `StorageCompression`
    package func snapshotFile(at path: String, operation: String, sessionId: String,
                              observeOriginal: ((Data?) -> Void)? = nil) throws -> String {
        let snapshotId = "\(sessionId)_\(Date().timeIntervalSince1970)_\(UUID().uuidString.prefix(8))"
        let existed = fileManager.fileExists(atPath: path)
        var payload: Data?
        var encoding = "raw"
        if existed {
            let content = try Data(contentsOf: URL(fileURLWithPath: path))
            observeOriginal?(content)
            if let compressed = StorageCompression.compress(content) {
                payload = compressed
                encoding = "zlib"
            } else {
                payload = content
            }
        } else {
            observeOriginal?(nil)
        }
        try database.db.run("""
            INSERT OR REPLACE INTO \(table)
            (id, file_path, operation, session_id, created_at, existed, encoding, payload)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                snapshotId,
                path,
                operation,
                sessionId,
                Date().timeIntervalSince1970,
                existed ? 1 : 0,
                encoding,
                payload.map { Blob(bytes: [UInt8]($0)) }
            ])
        return snapshotId
    }

    /// Снимок произвольных данных (не файла) — для undo состояний,
    /// которые живут таблицами БД (чеклист сессии после §4).
    ///
    /// - Input: данные (nil = состояния не было), виртуальный путь, операция, сессия.
    /// - Output: id снимка.
    /// - What: та же строка снимка, что у `snapshotFile`, payload сжат как обычно.
    /// - Dependencies: `StorageCompression`
    @discardableResult
    package func snapshotData(_ data: Data?, filePath: String, operation: String, sessionId: String) throws -> String {
        let snapshotId = "\(sessionId)_\(Date().timeIntervalSince1970)_\(UUID().uuidString.prefix(8))"
        var payload: Data?
        var encoding = "raw"
        if let data {
            if let compressed = StorageCompression.compress(data) {
                payload = compressed
                encoding = "zlib"
            } else {
                payload = data
            }
        }
        try database.db.run("""
            INSERT OR REPLACE INTO \(table)
            (id, file_path, operation, session_id, created_at, existed, encoding, payload)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                snapshotId,
                filePath,
                operation,
                sessionId,
                Date().timeIntervalSince1970,
                data != nil ? 1 : 0,
                encoding,
                payload.map { Blob(bytes: [UInt8]($0)) }
            ])
        return snapshotId
    }

    /// Данные снимка как были сохранены (`snapshotData`): nil, если
    /// состояния до правки не существовало.
    ///
    /// - Input: `snapshotId`.
    /// - Output: распакованные данные или nil.
    /// - What: только чтение строки снимка, файл не трогает.
    /// - Dependencies: `StorageCompression`
    package func restoreData(snapshotId: String) throws -> Data? {
        // Ошибка БД уходит вызывающему как есть, а не маскируется под «снимка нет».
        let rows = try SQLiteSafeQuery.rows(database.db.prepare("""
            SELECT existed, encoding, payload
            FROM \(table) WHERE id = ? LIMIT 1
            """, [snapshotId]))
        guard let row = rows.first,
            let existed = intValue(row[0]),
            let encoding = row[1] as? String else {
            throw SnapshotError.snapshotNotFound
        }
        guard existed != 0 else { return nil }
        guard let blob = row[2] as? Blob else {
            throw SnapshotError.snapshotNotFound
        }
        let stored = Data(blob.bytes)
        if encoding == "zlib" {
            do {
                return try StorageCompression.decompress(stored)
            } catch {
                throw SnapshotError.invalidMetadata
            }
        }
        return stored
    }

    /// - Input: `snapshotId`.
    /// - Output: нет (throws при отсутствии снимка).
    /// - What: восстанавливает файл из BLOB или удаляет созданный.
    /// - Dependencies: `DatabaseManager` (namespace)
    package func restoreFromSnapshot(snapshotId: String) throws {
        // Ошибка БД уходит вызывающему как есть, а не маскируется под «снимка нет».
        let rows = try SQLiteSafeQuery.rows(database.db.prepare("""
            SELECT file_path, existed, encoding, payload
            FROM \(table) WHERE id = ? LIMIT 1
            """, [snapshotId]))
        guard let row = rows.first,
            let filePath = row[0] as? String,
            let existed = intValue(row[1]),
            let encoding = row[2] as? String else {
            throw SnapshotError.snapshotNotFound
        }

        // The file did not exist before the operation; undo restores that
        // "absent" state instead of writing empty content.
        if existed == 0 {
            if fileManager.fileExists(atPath: filePath) {
                try fileManager.removeItem(atPath: filePath)
            }
            return
        }

        guard let blob = row[3] as? Blob else {
            throw SnapshotError.snapshotNotFound
        }
        let stored = Data(blob.bytes)
        let content: Data
        if encoding == "zlib" {
            do {
                content = try StorageCompression.decompress(stored)
            } catch {
                throw SnapshotError.invalidMetadata
            }
        } else {
            content = stored
        }
        try content.write(to: URL(fileURLWithPath: filePath), options: .atomic)
    }

    /// - Input: `snapshotId`.
    /// - Output: нет.
    /// - What: удаляет снапшот из таблицы, ошибки игнорирует.
    /// - Dependencies: `database.db`, `table`.
    package func deleteSnapshot(snapshotId: String) {
        AppLog.attempt("Delete snapshot \(snapshotId)") {
            try database.db.run("DELETE FROM \(table) WHERE id = ?", [snapshotId])
        }
    }

    /// - Input: нет.
    /// - Output: суммарный размер payload снапшотов.
    /// - What: SUM(length(payload)) через SQLiteSafeQuery; 0 при ошибке.
    /// - Dependencies: `database.db`, `SQLiteSafeQuery`, `intValue`.
    package func snapshotsSizeBytes() -> UInt64 {
        guard let rows = AppLog.attempt("Measure snapshot storage", {
            try SQLiteSafeQuery.rows(database.db.prepare(
                "SELECT COALESCE(SUM(length(payload)), 0) FROM \(table)"
            ))
        }), let total = intValue(rows.first?[0]), total > 0 else {
            return 0
        }
        return UInt64(total)
    }

    // MARK: - Schema

    private static let ensuredSchemaKeys = Mutex<Set<String>>([])

    /// - Input: `db`, `table`.
    /// - Output: нет (throws при ошибке DDL).
    /// - What: создаёт таблицу снимков один раз на соединение.
    /// - Dependencies: `createTable`, `ensuredSchemaKeys`
    package static func ensureSchema(db: Connection, table: String) throws {
        let schemaKey = "\(ObjectIdentifier(db))|\(table)"
        if ensuredSchemaKeys.withLock({ $0.contains(schemaKey) }) { return }
        try createTable(db: db, table: table)
        ensuredSchemaKeys.withLock { _ = $0.insert(schemaKey) }
    }

    /// - Input: `db`, `table`.
    /// - Output: нет (throws при ошибке DDL).
    /// - What: `CREATE TABLE IF NOT EXISTS` без кэша (восстановление бэкапа).
    /// - Dependencies: `Connection.execute`
    package static func createTable(db: Connection, table: String) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS \(table) (
                id TEXT PRIMARY KEY NOT NULL,
                file_path TEXT NOT NULL,
                operation TEXT NOT NULL,
                session_id TEXT NOT NULL,
                created_at REAL NOT NULL,
                existed INTEGER NOT NULL,
                encoding TEXT NOT NULL,
                payload BLOB
            )
            """)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: забывает кэш DDL после DROP namespace (таблицу надо создать заново).
    /// - Dependencies: `ensuredSchemaKeys`
    package static func resetSchemaCache() {
        ensuredSchemaKeys.withLock { $0.removeAll() }
    }

    /// - Input: SQLite-биндинг.
    /// - Output: Int или nil.
    /// - What: приводит Int64/Int/Double к Int.
    /// - Dependencies: `Binding`.
    private func intValue(_ value: Binding?) -> Int? {
        if let value = value as? Int64 { return Int(value) }
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        return nil
    }
}

import Foundation
import SQLite

/// Project file index, stored as rows in the SINGLE global database
/// (`~/.mycoder/mycoder.db`) under the project's namespace.
///
/// Директива владельца 2026-12-13: `<project>/.mycoder` не существует, и
/// никакого гигантского `file_index.json`. Одна строка на файл + zlib для
/// searchableText: метаданные фильтруются/удаляются SQL-ом, а не разбором
/// стомегабайтного JSON на каждый запрос.
///
/// A big repo's records are still cached in memory per project and reloaded
/// only when the stored revision changes.
final class ProjectFileIndexStore {
    private struct Entry {
        let revision: String
        let records: [FileIndexRecord]
    }

    private struct StoredMetadata: Equatable {
        let hash: String
        let size: Int
        let mtime: Double
        let language: String
    }

    private static let lock = NSLock()
    /// Одна конкурентная точка доступа к Connection: load() зовётся с
    /// FSEvents-очереди и с main одновременно, SQLite.swift Connection не
    /// потокобезопасен.
    private static let dbLock = NSLock()
    private static var cache: [String: Entry] = [:]
    /// Таблицы, уже созданные в этом соединении. DDL на каждый load/save —
    /// write-попытка на общей БД (BUSY-спин под нагрузкой, аудит 2026-12-14).
    /// Ключ включает identity соединения: после wipe-and-reopen кэш не врёт.
    private static var ensuredSchemaKeys: Set<String> = []

    static let kind = "file_index"

    static func owner(projectPath: String) -> String {
        IdentifierNormalization.projectID(for: projectPath)
    }

    static func tableName(projectPath: String) -> String {
        "\(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: projectPath))_file_index"
    }

    private static func metaTableName(projectPath: String) -> String {
        "\(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: projectPath))_file_index_meta"
    }

    static func load(
        projectPath: String,
        database: DatabaseManager = .shared,
        fileManager: FileManager = .default
    ) -> [FileIndexRecord] {
        dbLock.lock()
        defer { dbLock.unlock() }
        return loadUnlocked(projectPath: projectPath, database: database)
    }

    private static func loadUnlocked(
        projectPath: String,
        database: DatabaseManager = .shared
    ) -> [FileIndexRecord] {
        guard !projectPath.isEmpty, let db = database.db else { return [] }
        let owner = owner(projectPath: projectPath)
        let table = tableName(projectPath: projectPath)
        let meta = metaTableName(projectPath: projectPath)
        guard ensureSchema(db: db, table: table, meta: meta) else { return [] }
        let revision = readRevision(db: db, meta: meta) ?? ""

        lock.lock()
        if let entry = cache[owner], entry.revision == revision {
            let records = entry.records
            lock.unlock()
            return records
        }
        lock.unlock()

        guard let rows = try? SQLiteSafeQuery.rows(db.prepare(
            "SELECT path, hash, size, mtime, language, text FROM \(table) ORDER BY path"
        )) else { return [] }

        var records: [FileIndexRecord] = []
        records.reserveCapacity(rows.count)
        for row in rows {
            guard let path = row[0] as? String,
                  let hash = row[1] as? String,
                  let size = intValue(row[2]),
                  let mtime = doubleValue(row[3]),
                  let language = row[4] as? String else { continue }
            var text: String?
            if let blob = row[5] as? Blob {
                let data = Data(blob.bytes)
                if let raw = StorageCompression.decompress(data) {
                    text = String(data: raw, encoding: .utf8)
                } else {
                    text = String(data: data, encoding: .utf8)
                }
            }
            records.append(FileIndexRecord(
                path: path,
                hash: hash,
                size: size,
                lastModified: mtime,
                language: language,
                searchableText: text
            ))
        }

        lock.lock()
        cache[owner] = Entry(revision: revision, records: records)
        lock.unlock()
        return records
    }

    static func save(
        projectPath: String,
        records: [FileIndexRecord],
        database: DatabaseManager = .shared
    ) {
        dbLock.lock()
        defer { dbLock.unlock() }
        saveUnlocked(projectPath: projectPath, records: records, database: database)
    }

    private static func saveUnlocked(
        projectPath: String,
        records: [FileIndexRecord],
        database: DatabaseManager = .shared
    ) {
        guard !projectPath.isEmpty, let db = database.db else { return }
        let owner = owner(projectPath: projectPath)
        let table = tableName(projectPath: projectPath)
        let meta = metaTableName(projectPath: projectPath)
        guard ensureSchema(db: db, table: table, meta: meta) else { return }

        let existing = existingMetadata(db: db, table: table)
        let currentPaths = Set(records.map(\.path))
        let revision = UUID().uuidString

        do {
            try db.transaction {
                let upsert = try db.prepare("""
                    INSERT OR REPLACE INTO \(table)
                    (path, hash, size, mtime, language, text)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """)
                let delete = try db.prepare("DELETE FROM \(table) WHERE path = ?")
                for record in records {
                    let metadata = StoredMetadata(
                        hash: record.hash,
                        size: record.size,
                        mtime: record.lastModified,
                        language: record.language
                    )
                    if existing[record.path] == metadata { continue }
                    let textBlob: Data?
                    if let text = record.searchableText, let raw = text.data(using: .utf8) {
                        textBlob = StorageCompression.compressed(raw) ?? raw
                    } else {
                        textBlob = nil
                    }
                    try upsert.run([
                        record.path,
                        record.hash,
                        record.size,
                        record.lastModified,
                        record.language,
                        textBlob.map { Blob(bytes: [UInt8]($0)) }
                    ])
                }
                for path in existing.keys where !currentPaths.contains(path) {
                    try delete.run([path])
                }
                try db.run("""
                    INSERT OR REPLACE INTO \(meta) (key, value) VALUES ('revision', ?)
                    """, [revision])
            }
        } catch {
            return
        }

        lock.lock()
        cache[owner] = Entry(revision: revision, records: records)
        lock.unlock()
    }

    /// Drop the in-memory cache when a project namespace is deleted.
    static func invalidate(projectPath: String) {
        lock.lock()
        cache.removeValue(forKey: owner(projectPath: projectPath))
        lock.unlock()
    }

    // MARK: - Schema

    @discardableResult
    private static func ensureSchema(db: Connection, table: String, meta: String) -> Bool {
        let schemaKey = "\(ObjectIdentifier(db))|\(table)|\(meta)"
        if ensuredSchemaKeys.contains(schemaKey) { return true }
        let filesSQL = """
            CREATE TABLE IF NOT EXISTS \(table) (
                path TEXT PRIMARY KEY NOT NULL,
                hash TEXT NOT NULL,
                size INTEGER NOT NULL,
                mtime REAL NOT NULL,
                language TEXT NOT NULL,
                text BLOB
            )
            """
        let metaSQL = """
            CREATE TABLE IF NOT EXISTS \(meta) (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL
            )
            """
        guard (try? db.execute(filesSQL)) != nil else { return false }
        guard (try? db.execute(metaSQL)) != nil else { return false }
        ensuredSchemaKeys.insert(schemaKey)
        return true
    }

    private static func readRevision(db: Connection, meta: String) -> String? {
        guard let rows = try? SQLiteSafeQuery.rows(db.prepare(
            "SELECT value FROM \(meta) WHERE key = 'revision' LIMIT 1"
        )) else { return nil }
        return rows.first?[0] as? String
    }

    private static func existingMetadata(db: Connection, table: String) -> [String: StoredMetadata] {
        guard let rows = try? SQLiteSafeQuery.rows(db.prepare(
            "SELECT path, hash, size, mtime, language FROM \(table)"
        )) else { return [:] }
        var result: [String: StoredMetadata] = [:]
        result.reserveCapacity(rows.count)
        for row in rows {
            guard let path = row[0] as? String,
                  let hash = row[1] as? String,
                  let size = intValue(row[2]),
                  let mtime = doubleValue(row[3]),
                  let language = row[4] as? String else { continue }
            result[path] = StoredMetadata(hash: hash, size: size, mtime: mtime, language: language)
        }
        return result
    }

    private static func intValue(_ value: Binding?) -> Int? {
        if let value = value as? Int64 { return Int(value) }
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        return nil
    }

    private static func doubleValue(_ value: Binding?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int64 { return Double(value) }
        if let value = value as? Int { return Double(value) }
        return nil
    }
}

import Foundation
import Synchronization
import SQLite
import MyCoderCore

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
package final class ProjectFileIndexStore {
    private struct Entry: Sendable {
        let generation: DatabaseStartupReadReceipt
        let revision: String
        let records: [FileIndexRecord]
    }

    private struct StoredMetadata: Equatable {
        package let hash: String
        package let size: Int
        package let mtime: Double
        package let language: String
    }

    /// Одна конкурентная точка доступа к Connection: load() зовётся с
    /// FSEvents-очереди и с main одновременно, SQLite.swift Connection не
    /// потокобезопасен.
    private static let dbLock = NSLock()
    /// Кэш индекса под `Mutex` (книга, п. 4.2): без @unchecked-глобала.
    private static let cache = Mutex<[String: Entry]>([:])
    /// Таблицы, уже созданные в этом соединении. DDL на каждый load/save —
    /// write-попытка на общей БД (BUSY-спин под нагрузкой, аудит 2026-12-14).
    /// Ключ включает identity соединения: после wipe-and-reopen кэш не врёт.
    private static let ensuredSchemaKeys = Mutex<Set<String>>([])

    package static let kind = "file_index"

    /// - Input: `projectPath`.
    /// - Output: канонический путь проекта.
    /// - What: ключ кэша и namespace-записей индекса.
    /// - Dependencies: `IdentifierNormalization`
    package static func owner(projectPath: String) -> String {
        IdentifierNormalization.projectID(for: projectPath)
    }

    /// - Input: `projectPath`.
    /// - Output: `<prefix>_file_index`.
    /// - What: имя таблицы файлового индекса проекта.
    /// - Dependencies: `ProjectDatabaseManager.resolveNamespacePrefix`
    package static func tableName(projectPath: String) -> String {
        "\(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: projectPath))_file_index"
    }

    /// - Input: `projectPath`.
    /// - Output: `<prefix>_file_index_meta`.
    /// - What: имя таблицы метаданных индекса.
    /// - Dependencies: `ProjectDatabaseManager.resolveNamespacePrefix`
    private static func metaTableName(projectPath: String) -> String {
        "\(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: projectPath))_file_index_meta"
    }

    /// - Input: `projectPath`, `database`, `fileManager`.
    /// - Output: записи индекса из БД (кэш по revision).
    /// - What: читает строки индекса под dbLock.
    /// - Dependencies: `DatabaseManager`, кэш по revision
    package static func load(
        projectPath: String,
        database: DatabaseManager = .shared,
        fileManager: FileManager = .default
    ) -> [FileIndexRecord] {
        dbLock.lock()
        defer { dbLock.unlock() }
        return loadUnlocked(projectPath: projectPath, database: database)
    }

    /// - Input: exact project root and its already installed database.
    /// - Output: stored records, or an empty result for a cold/missing index.
    /// - What: read existing tables only; indexing, not outgoing context, provisions them.
    /// - Dependencies: dbLock and the existing revision cache.
    package static func loadExisting(projectPath: String, database: DatabaseManager) -> [FileIndexRecord] {
        dbLock.lock()
        defer { dbLock.unlock() }
        // The revision cache is also fenced by the actual database generation.
        return loadUnlocked(projectPath: projectPath, database: database, createIfMissing: false)
    }

    /// - Input: project, existing database and permission to initialize the index.
    /// - Output: records; requires dbLock.
    /// - What: only index lifecycle callers may create the index tables.
    /// - Dependencies: DatabaseManager and the revision cache.
    private static func loadUnlocked(
        projectPath: String,
        database: DatabaseManager = .shared,
        createIfMissing: Bool = true
    ) -> [FileIndexRecord] {
        guard !projectPath.isEmpty, let db = database.db else { return [] }
        let owner = owner(projectPath: projectPath)
        let table = tableName(projectPath: projectPath)
        let meta = metaTableName(projectPath: projectPath)
        if createIfMissing {
            guard ensureSchema(db: db, table: table, meta: meta) else { return [] }
        } else {
            guard existingIndexTables(db: db, table: table, meta: meta) else { return [] }
        }
        let revision = readRevision(db: db, meta: meta) ?? ""
        let generation = database.preparedReceipt(for: db)

        if let generation, !revision.isEmpty, let entry = cache.withLock({ $0[owner] }),
           entry.generation == generation, entry.revision == revision {
            return entry.records
        }

        guard let rows = AppLog.attempt("Load file index \(table)", {
            try SQLiteSafeQuery.rows(db.prepare(
                "SELECT path, hash, size, mtime, language, text FROM \(table) ORDER BY path"
            ))
        }) else { return [] }

        let records = decodeIndexRecords(rows)
        if let generation, !revision.isEmpty, database.preparedReceipt(for: db) == generation {
            cache.withLock { $0[owner] = Entry(generation: generation, revision: revision, records: records) }
        }
        return records
    }

    /// - Input: the rows of one decoded project index read.
    /// - Output: typed records with supported legacy text encoding.
    /// - What: decode indexed text and skip malformed rows, without prior-cache or SQLite side effects.
    /// - Dependencies: SQLite Blob and StorageCompression.
    private static func decodeIndexRecords(_ rows: [[Binding?]]) -> [FileIndexRecord] {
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
                let raw: Data
                do {
                    raw = try StorageCompression.decompress(data)
                } catch {
                    // Older rows kept the text uncompressed: read the blob as is.
                    raw = data
                }
                text = String(data: raw, encoding: .utf8)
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

        return records
    }

    /// - Input: `projectPath`, `records`, `database`.
    /// - Output: нет.
    /// - What: дифф-записывает индекс строками под dbLock.
    /// - Dependencies: `DatabaseManager`
    package static func save(
        projectPath: String,
        records: [FileIndexRecord],
        database: DatabaseManager = .shared
    ) {
        dbLock.lock()
        defer { dbLock.unlock() }
        saveUnlocked(projectPath: projectPath, records: records, database: database)
    }

    /// - Input: `projectPath`, `records`, `database`.
    /// - Output: нет.
    /// - What: то же, вызывающему нужен dbLock.
    /// - Dependencies: `DatabaseManager`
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

        if let generation = database.preparedReceipt(for: db) {
            cache.withLock { $0[owner] = Entry(generation: generation, revision: revision, records: records) }
        }
    }

    /// Drop the in-memory cache when a project namespace is deleted.
    /// - Input: `projectPath`.
    /// - Output: нет.
    /// - What: сбрасывает кэш индекса проекта.
    /// - Dependencies: кэш `ProjectFileIndexStore`
    package static func invalidate(projectPath: String) {
        _ = cache.withLock { $0.removeValue(forKey: owner(projectPath: projectPath)) }
    }

    // MARK: - Schema

    /// - Input: current connection and exact catalog names.
    /// - Output: whether both index tables already exist.
    /// - What: do not create a cold index or read a cached catalog from another database.
    /// - Dependencies: SQLite catalog.
    private static func existingIndexTables(db: Connection, table: String, meta: String) -> Bool {
        AppLog.attempt("Read existing index catalog") {
            try db.scalar("""
                SELECT count(*) FROM sqlite_master
                WHERE type = 'table' AND name COLLATE BINARY IN (?, ?)
                """, table, meta) as? Int64 == 2
        } == true
    }

    @discardableResult
    /// - Input: `db`, `table`, `meta`.
    /// - Output: true, если таблицы готовы.
    /// - What: создаёт таблицы один раз на соединение.
    /// - Dependencies: `Connection.execute`
    private static func ensureSchema(db: Connection, table: String, meta: String) -> Bool {
        let schemaKey = "\(ObjectIdentifier(db))|\(table)|\(meta)"
        if ensuredSchemaKeys.withLock({ $0.contains(schemaKey) }) { return true }
        guard AppLog.attempt("Create file index tables \(table)", {
            try createTables(db: db, table: table, meta: meta)
        }) != nil else { return false }
        ensuredSchemaKeys.withLock { _ = $0.insert(schemaKey) }
        return true
    }

    /// - Input: `db`, `table`, `meta`.
    /// - Output: нет (throws при ошибке DDL).
    /// - What: `CREATE TABLE IF NOT EXISTS` индекса и его meta без кэша
    ///   (восстановление бэкапа).
    /// - Dependencies: `Connection.execute`
    package static func createTables(db: Connection, table: String, meta: String) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS \(table) (
                path TEXT PRIMARY KEY NOT NULL,
                hash TEXT NOT NULL,
                size INTEGER NOT NULL,
                mtime REAL NOT NULL,
                language TEXT NOT NULL,
                text BLOB
            )
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS \(meta) (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL
            )
            """)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: забывает кэш DDL после DROP namespace (таблицы надо создать заново).
    /// - Dependencies: `ensuredSchemaKeys`
    package static func resetSchemaCache() {
        ensuredSchemaKeys.withLock { $0.removeAll() }
    }

    /// - Input: `db`, `meta`.
    /// - Output: revision индекса или nil.
    /// - What: читает служебную метку ревизии.
    /// - Dependencies: `SQLiteSafeQuery`
    private static func readRevision(db: Connection, meta: String) -> String? {
        guard let rows = AppLog.attempt("Read file index revision", {
            try SQLiteSafeQuery.rows(db.prepare(
                "SELECT value FROM \(meta) WHERE key = 'revision' LIMIT 1"
            ))
        }) else { return nil }
        return rows.first?[0] as? String
    }

    /// - Input: `db`, `table`.
    /// - Output: метаданные по путям файлов.
    /// - What: читает колонки метаданных для диффа записи.
    /// - Dependencies: `SQLiteSafeQuery`
    private static func existingMetadata(db: Connection, table: String) -> [String: StoredMetadata] {
        guard let rows = AppLog.attempt("Read file index metadata \(table)", {
            try SQLiteSafeQuery.rows(db.prepare(
                "SELECT path, hash, size, mtime, language FROM \(table)"
            ))
        }) else { return [:] }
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

    /// - Input: `value` — SQLite-биндинг.
    /// - Output: Int или nil.
    /// - What: приводит Int64/Int/Double к Int.
    /// - Dependencies: `Binding`.
    private static func intValue(_ value: Binding?) -> Int? {
        if let value = value as? Int64 { return Int(value) }
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        return nil
    }

    /// - Input: `value` — SQLite-биндинг.
    /// - Output: Double или nil.
    /// - What: приводит Double/Int64/Int к Double.
    /// - Dependencies: `Binding`.
    private static func doubleValue(_ value: Binding?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int64 { return Double(value) }
        if let value = value as? Int { return Double(value) }
        return nil
    }
}

import Foundation
import SQLite
import MyCoderCore

/// Per-project memory table. One row per fact, scoped to the project's
/// namespace inside the single global database (директива 2026-11-14) —
/// the same database that holds sessions and the spec wizard.
package struct ProjectMemoryStore {
    package let db: Connection
    /// Префикс пространства имён проекта (`ProjectTableNamespace.tablePrefix`).
    package let prefix: String

    package init(db: Connection, prefix: String) {
        self.db = db
        self.prefix = prefix
    }

    private var chunks: Table { Table("\(prefix)_memory_chunks") }
    private static let id = Expression<String>("id")
    private static let projectId = Expression<String>("project_id")
    private static let kind = Expression<String>("kind")
    private static let text = Expression<String>("text")
    private static let files = Expression<String>("files_json")
    private static let tags = Expression<String>("tags_json")
    private static let sourceMessageId = Expression<String?>("source_message_id")
    private static let createdAt = Expression<Int64>("created_at")
    private static let updatedAt = Expression<Int64>("updated_at")

    /// Idempotent: called every time a project database is opened for memory,
    /// so old databases gain the table without a migration step.
    /// - Input: `db` — Connection, `prefix` — String
    /// - Output: нет
    /// - What: Idempotent: called every time a project database is opened for memory, so old databases gain the table without a migration step.
    /// - Dependencies: `Connection`, `Table`
    package static func createSchema(_ db: Connection, prefix: String) throws {
        let chunks = Table("\(prefix)_memory_chunks")
        try db.run(chunks.create(ifNotExists: true) { table in
            table.column(id, primaryKey: true)
            table.column(projectId)
            table.column(kind)
            table.column(text)
            table.column(files)
            table.column(tags)
            table.column(sourceMessageId)
            table.column(createdAt)
            table.column(updatedAt)
        })
        try db.run(chunks.createIndex(updatedAt, ifNotExists: true))
    }

    /// Insert or update by id. The creation time of an existing entry is kept,
    /// so re-remembering a fact does not rewrite its history.
    /// - Input: `chunk` — ProjectMemoryChunk
    /// - Output: нет
    /// - What: Insert or update by id. The creation time of an existing entry is kept, so re-remembering a fact does not rewrite its history.
    /// - Dependencies: `ProjectMemoryChunk`
    package func upsert(_ chunk: ProjectMemoryChunk) throws {
        let existingCreated = try db.pluck(chunks.filter(Self.id == chunk.id))?[Self.createdAt]
        try db.run(chunks.insert(or: .replace,
                                 Self.id <- chunk.id,
                                 Self.projectId <- chunk.projectID,
                                 Self.kind <- chunk.kind,
                                 Self.text <- chunk.text,
                                 Self.files <- Self.encode(chunk.files),
                                 Self.tags <- Self.encode(chunk.tags),
                                 Self.sourceMessageId <- chunk.sourceMessageID,
                                 Self.createdAt <- existingCreated ?? chunk.createdAt,
                                 Self.updatedAt <- chunk.updatedAt))
    }

    /// - Input: `limit`.
    /// - Output: чанки памяти, свежие сверху.
    /// - What: сортирует по updatedAt desc, id asc и ограничивает.
    /// - Dependencies: `db`, `chunks`, `ProjectMemoryChunk`.
    package func all(limit: Int = 500) throws -> [ProjectMemoryChunk] {
        guard limit > 0 else { return [] }
        let rows = try db.prepare(
            chunks.order(Self.updatedAt.desc, Self.id.asc).limit(limit)
        )
        return rows.compactMap { row in
            ProjectMemoryChunk(
                id: row[Self.id],
                projectID: row[Self.projectId],
                kind: row[Self.kind],
                text: row[Self.text],
                files: Self.decode(row[Self.files]),
                tags: Self.decode(row[Self.tags]),
                sourceMessageID: row[Self.sourceMessageId],
                createdAt: row[Self.createdAt],
                updatedAt: row[Self.updatedAt]
            )
        }
    }

    /// Майнинг ленты в хранилище: извлекает кандидатов из сообщений и пишет
    /// только новые (по стабильному id текста). Повторный проход идемпотентен.
    ///
    /// - Input: `sourceMessages` — лента; `projectPath` — корень проекта.
    /// - Output: добавленные чанки.
    /// - What: читает существующие id, майнит, upsert'ит только новое.
    /// - Dependencies: `ProjectMemoryExtraction.candidates`, `upsert`.
    @discardableResult
    package func mineAndPersist(sourceMessages: [ProjectMemoryExtraction.SourceMessage],
                        projectPath: String,
                        maxCandidates: Int = 20) throws -> [ProjectMemoryChunk] {
        let existingIDs = Set(try all(limit: 5_000).map(\.id))
        let candidates = ProjectMemoryExtraction.candidates(
            from: sourceMessages,
            existingIDs: existingIDs,
            projectPath: projectPath,
            maxCandidates: maxCandidates
        )
        for candidate in candidates {
            try upsert(candidate)
        }
        return candidates
    }

    /// Retrieval by entity, tag or text. The ranking is deterministic (see
    /// `ProjectMemoryRanker`), so a repeated message reuses the same facts.
    /// - Input: `query` — String, `limit` — Int
    /// - Output: [ProjectMemoryChunk]
    /// - What: Retrieval by entity, tag or text. The ranking is deterministic (see `ProjectMemoryRanker`), so a repeated message reuses the same facts.
    /// - Dependencies: `ProjectMemoryChunk`, `ProjectMemoryRanker.rank`
    package func search(_ query: String, limit: Int = 5) throws -> [ProjectMemoryChunk] {
        ProjectMemoryRanker.rank(try all(limit: 500), query: query, limit: limit)
    }

    @discardableResult
    /// - Input: id чанка.
    /// - Output: true, если что-то удалено.
    /// - What: delete по id и проверка числа строк.
    /// - Dependencies: `db`, `chunks`.
    package func delete(id chunkID: String) throws -> Bool {
        try db.run(chunks.filter(Self.id == chunkID).delete()) > 0
    }

    /// - Input: нет.
    /// - Output: число чанков.
    /// - What: `db.scalar(chunks.count)`.
    /// - Dependencies: `db`, `chunks`.
    package func count() throws -> Int {
        try db.scalar(chunks.count)
    }

    // MARK: - Loading for a send

    /// Reads the project's memory for the outgoing turn. Throws when the
    /// project database cannot be opened — the caller turns that into a
    /// visible warning instead of silently sending without memory.
    /// - Input: `projectPath` — String, `limit` — Int
    /// - Output: [ProjectMemoryChunk]
    /// - What: Reads the project's memory for the outgoing turn. Throws when the project database cannot be opened — the caller turns that into a visible warning instead of silently sending without memory.
    /// - Dependencies: `ProjectMemoryChunk`, `ProjectDatabaseManager.manager`
    package static func loadChunks(projectPath: String, limit: Int = 500) throws -> [ProjectMemoryChunk] {
        guard !projectPath.isEmpty else { return [] }
        let manager = try ProjectDatabaseManager.manager(forProjectPath: projectPath)
        return try manager.makeMemoryStore().all(limit: limit)
    }

    // MARK: - JSON

    /// - Input: строки.
    /// - Output: JSON-массив; `[]` для пустого/ошибки.
    /// - What: кодирует значения для хранения.
    /// - Dependencies: `JSONEncoder`.
    private static func encode(_ values: [String]) -> String {
        guard !values.isEmpty,
              let data = AppLog.attempt("Encode project memory values", { try JSONEncoder().encode(values) }),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    /// - Input: JSON-строка.
    /// - Output: массив строк или [].
    /// - What: декодирует с защитой от битого JSON.
    /// - Dependencies: `JSONDecoder`.
    private static func decode(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8),
              let values = AppLog.attempt("Decode project memory values", {
                  try JSONDecoder().decode([String].self, from: data)
              }) else { return [] }
        return values
    }
}

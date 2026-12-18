import Foundation
import Synchronization
import SQLite
import MyCoderCore

/// The code graph lives in the project's namespace inside the SINGLE global
/// database (`~/.mycoder/mycoder.db`), never in `<project>/.mycoder/`.
///
/// Директива владельца 2026-12-13: служебные данные проекта не создают
/// папку в проекте. Префиксные таблицы (`p_<hex>_code_*`) дают изоляцию
/// между проектами и автоматически попадают в namespace-бэкап/удаление.
package struct CodeIndexStore {
    package let db: Connection
    package let tablePrefix: String

    package init(db: Connection, tablePrefix: String) {
        self.db = db
        self.tablePrefix = tablePrefix
    }

    private static let ensuredSchemaKeys = Mutex<Set<String>>([])

    private var filesTable: String { "\(tablePrefix)_code_files" }
    private var symbolsTable: String { "\(tablePrefix)_code_symbols" }
    private var edgesTable: String { "\(tablePrefix)_code_edges" }

    /// - Input: `projectPath` — путь проекта.
    /// - Output: хранилище индекса над БД проекта; бросает `noProject` на пустой путь.
    /// - What: открывает БД проекта и создаёт схему индекса, если её нет.
    /// - Dependencies: `ProjectDatabaseManager`, `createSchema`.
    package static func open(projectPath: String) throws -> CodeIndexStore {
        guard !projectPath.isEmpty else { throw CodeIndexError.noProject }
        let manager = try ProjectDatabaseManager.manager(forProjectPath: projectPath)
        let store = CodeIndexStore(db: manager.db, tablePrefix: manager.tablePrefix)
        try store.createSchema()
        return store
    }

    /// Every statement is idempotent, so an existing namespace gains new
    /// columns/tables on the next open instead of requiring a migration.
    /// Повторные open() в том же соединении DDL не гоняют: кэш по соединению
    /// (после reopen соединения ключ другой).
    /// - Input: нет.
    /// - Output: нет; бросает ошибку SQL при неудачном DDL.
    /// - What: создаёт таблицы индекса один раз на соединение и префикс.
    /// - Dependencies: `ensuredSchemaKeys`, `createSchemaUnlocked`.
    package func createSchema() throws {
        let schemaKey = "\(ObjectIdentifier(db))|\(tablePrefix)"
        if Self.ensuredSchemaKeys.withLock({ $0.contains(schemaKey) }) { return }
        try createSchemaUnlocked()
        Self.ensuredSchemaKeys.withLock { _ = $0.insert(schemaKey) }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: забывает кэш DDL после DROP namespace (таблицы надо создать заново).
    /// - Dependencies: `ensuredSchemaKeys`
    package static func resetSchemaCache() {
        ensuredSchemaKeys.withLock { $0.removeAll() }
    }

    /// - Input: нет (соединение и префикс хранилища).
    /// - Output: нет (throws при ошибке DDL).
    /// - What: DDL кодграфа без кэша; восстановление бэкапа создаёт таблицы
    ///   до копирования строк.
    /// - Dependencies: `Connection.execute`
    package func createSchemaUnlocked() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS \(filesTable) (
                path TEXT PRIMARY KEY,
                language TEXT NOT NULL,
                hash TEXT NOT NULL,
                size INTEGER NOT NULL,
                mtime REAL NOT NULL,
                status TEXT NOT NULL DEFAULT 'active',
                extraction_json TEXT NOT NULL
            )
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS \(symbolsTable) (
                id TEXT PRIMARY KEY,
                path TEXT NOT NULL,
                name TEXT NOT NULL,
                name_lower TEXT NOT NULL,
                kind TEXT NOT NULL,
                start_line INTEGER NOT NULL,
                end_line INTEGER NOT NULL
            )
            """)
        try db.execute("CREATE INDEX IF NOT EXISTS \(tablePrefix)_code_symbols_name ON \(symbolsTable)(name_lower)")
        try db.execute("CREATE INDEX IF NOT EXISTS \(tablePrefix)_code_symbols_path ON \(symbolsTable)(path)")
        try db.execute("""
            CREATE TABLE IF NOT EXISTS \(edgesTable) (
                from_id TEXT NOT NULL,
                to_id TEXT NOT NULL,
                kind TEXT NOT NULL,
                confidence TEXT NOT NULL,
                PRIMARY KEY (from_id, to_id, kind)
            )
            """)
        try db.execute("CREATE INDEX IF NOT EXISTS \(tablePrefix)_code_edges_to ON \(edgesTable)(to_id)")
    }

    // MARK: - Files

    /// - Input: нет.
    /// - Output: состояние каждого проиндексированного файла по пути.
    /// - What: читает таблицу файлов; строки с битыми полями пропускает.
    /// - Dependencies: `filesTable`, `SQLiteSafeQuery`, `intValue`, `doubleValue`.
    package func fileStates() throws -> [String: CodeIndexFileState] {
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            "SELECT path, language, hash, size, mtime, status FROM \(filesTable)"
        ))
        var result: [String: CodeIndexFileState] = [:]
        for row in rows {
            guard let path = row[0] as? String,
                  let language = row[1] as? String,
                  let hash = row[2] as? String,
                  let size = intValue(row[3]),
                  let mtime = doubleValue(row[4]),
                  let status = row[5] as? String else { continue }
            result[path] = CodeIndexFileState(
                path: path,
                language: language,
                hash: hash,
                size: size,
                mtime: mtime,
                isStale: status != "active"
            )
        }
        return result
    }

    /// - Input: `path` — путь файла в индексе.
    /// - Output: состояние файла или nil, если строки нет.
    /// - What: одна строка таблицы файлов по пути.
    /// - Dependencies: `filesTable`, `SQLiteSafeQuery`.
    package func fileState(path: String) throws -> CodeIndexFileState? {
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            "SELECT path, language, hash, size, mtime, status FROM \(filesTable) WHERE path = ? LIMIT 1",
            [path]
        ))
        guard let row = rows.first,
              let language = row[1] as? String,
              let hash = row[2] as? String,
              let size = intValue(row[3]),
              let mtime = doubleValue(row[4]),
              let status = row[5] as? String else { return nil }
        return CodeIndexFileState(
            path: path,
            language: language,
            hash: hash,
            size: size,
            mtime: mtime,
            isStale: status != "active"
        )
    }

    /// Replaces one file's symbols and extraction in a single transaction, so
    /// a crash can never leave a half-written file row.
    /// - Input: разбор файла, его хэш, размер и mtime.
    /// - Output: нет; бросает ошибку SQL или `corruptRow`, если JSON не собрался.
    /// - What: заменяет символы и строку файла одной транзакцией.
    /// - Dependencies: `JSONEncoder`, `filesTable`, `symbolsTable`.
    package func write(_ extraction: CodeFileExtraction,
               hash: String,
               size: Int,
               mtime: Double) throws {
        let data = try JSONEncoder().encode(extraction)
        guard let json = String(data: data, encoding: .utf8) else {
            throw CodeIndexError.corruptRow(extraction.path)
        }
        try db.transaction {
            try db.run("DELETE FROM \(symbolsTable) WHERE path = ?", [extraction.path])
            let insert = """
                INSERT OR REPLACE INTO \(symbolsTable)
                (id, path, name, name_lower, kind, start_line, end_line)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """
            for symbol in extraction.symbols {
                try db.run(insert, [
                    symbol.id,
                    symbol.path,
                    symbol.name,
                    symbol.name.lowercased(),
                    symbol.kind,
                    symbol.startLine,
                    symbol.endLine
                ])
            }
            try db.run("""
                INSERT INTO \(filesTable) (path, language, hash, size, mtime, status, extraction_json)
                VALUES (?, ?, ?, ?, ?, 'active', ?)
                ON CONFLICT(path) DO UPDATE SET
                    language = excluded.language,
                    hash = excluded.hash,
                    size = excluded.size,
                    mtime = excluded.mtime,
                    status = 'active',
                    extraction_json = excluded.extraction_json
                """, [extraction.path, extraction.language, hash, size, mtime, json])
        }
    }

    /// Marks files whose content is gone or unreadable. Rows stay so a stale
    /// symbol id still resolves to a row and can answer "this file changed"
    /// instead of "unknown symbol".
    /// - Input: `paths` — пути исчезнувших или нечитаемых файлов.
    /// - Output: нет.
    /// - What: ставит файлам статус stale одной транзакцией; строки остаются.
    /// - Dependencies: `filesTable`.
    package func markStale(paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try db.transaction {
            for path in paths {
                try db.run("UPDATE \(filesTable) SET status = 'stale' WHERE path = ?", [path])
            }
        }
    }

    /// - Input: paths of files that are gone from the project or can no
    ///   longer be indexed (binary/unreadable).
    /// - Output: none.
    /// - What: deletes their file rows and symbols. Edges are rebuilt from
    ///   active files by the caller. Marking them stale instead left them
    ///   stale forever, so every search re-ran a full index (audit
    ///   2026-12-11, F50).
    /// - Dependencies: SQLite.
    package func remove(paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try db.transaction {
            for path in paths {
                let file = CodeNode.file(path)
                try db.run("""
                    DELETE FROM \(edgesTable)
                    WHERE from_id = ? OR to_id = ?
                       OR from_id IN (SELECT id FROM \(symbolsTable) WHERE path = ?)
                       OR to_id IN (SELECT id FROM \(symbolsTable) WHERE path = ?)
                    """, [file, file, path, path])
                try db.run("DELETE FROM \(symbolsTable) WHERE path = ?", [path])
                try db.run("DELETE FROM \(filesTable) WHERE path = ?", [path])
            }
        }
    }

    /// A file whose content hash is unchanged but whose mtime moved is not
    /// re-parsed; only its timestamp is refreshed.
    /// - Input: путь файла и новый mtime.
    /// - Output: нет.
    /// - What: обновляет время файла без повторного разбора.
    /// - Dependencies: `filesTable`.
    package func touch(path: String, mtime: Double) throws {
        try db.run("UPDATE \(filesTable) SET mtime = ?, status = 'active' WHERE path = ?", [mtime, path])
    }

    /// - Input: нет.
    /// - Output: разборы всех активных файлов, отсортированные по пути.
    /// - What: декодирует сохранённый JSON; битая строка — ошибка `corruptRow`.
    /// - Dependencies: `filesTable`, `JSONDecoder`.
    package func allActiveExtractions() throws -> [CodeFileExtraction] {
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            "SELECT path, extraction_json FROM \(filesTable) WHERE status = 'active' ORDER BY path"
        ))
        var result: [CodeFileExtraction] = []
        for row in rows {
            guard let path = row[0] as? String, let json = row[1] as? String else { continue }
            guard let data = json.data(using: .utf8) else {
                throw CodeIndexError.corruptRow(path)
            }
            do {
                result.append(try JSONDecoder().decode(CodeFileExtraction.self, from: data))
            } catch {
                throw CodeIndexError.corruptRow(path)
            }
        }
        return result
    }

    // MARK: - Symbols

    /// - Input: `path` — путь файла.
    /// - Output: символы файла по строке начала и имени.
    /// - What: выборка из таблицы символов.
    /// - Dependencies: `symbolsTable`, `decodeSymbol`.
    package func symbols(path: String) throws -> [CodeSymbol] {
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            """
            SELECT path, name, kind, start_line, end_line
            FROM \(symbolsTable) WHERE path = ? ORDER BY start_line, name
            """,
            [path]
        ))
        return rows.compactMap(decodeSymbol)
    }

    /// Symbols of files that are not stale — the same set `allActiveExtractions`
    /// would yield, without decoding every extraction JSON.
    /// - Input: нет.
    /// - Output: символы всех активных файлов.
    /// - What: один JOIN вместо декодирования JSON каждого файла.
    /// - Dependencies: `symbolsTable`, `filesTable`, `decodeSymbol`.
    package func allActiveSymbols() throws -> [CodeSymbol] {
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            """
            SELECT s.path, s.name, s.kind, s.start_line, s.end_line
            FROM \(symbolsTable) s
            JOIN \(filesTable) f ON f.path = s.path
            WHERE f.status = 'active'
            ORDER BY s.path, s.start_line, s.name
            """
        ))
        return rows.compactMap(decodeSymbol)
    }

    /// Every persisted edge (unresolved edges are never stored). Reusing the
    /// persisted graph keeps read-only impact analysis from rebuilding it on
    /// each turn; the rebuild stays in `ensureIndexed`, where writes happen.
    /// - Input: нет.
    /// - Output: все сохранённые рёбра графа.
    /// - What: читает таблицу рёбер; неизвестные виды и уверенность пропускает.
    /// - Dependencies: `edgesTable`, `CodeEdgeKind`, `CodeEdgeConfidence`.
    package func allEdges() throws -> [CodeEdge] {
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            "SELECT from_id, to_id, kind, confidence FROM \(edgesTable) ORDER BY from_id, to_id, kind"
        ))
        return rows.compactMap { row in
            guard let from = row[0] as? String,
                  let to = row[1] as? String,
                  let kind = (row[2] as? String).flatMap(CodeEdgeKind.init(rawValue:)),
                  let confidence = (row[3] as? String).flatMap(CodeEdgeConfidence.init(rawValue:)) else {
                return nil
            }
            return CodeEdge(from: from, to: to, kind: kind, confidence: confidence)
        }
    }

    /// - Input: `id` — идентификатор символа.
    /// - Output: символ или nil.
    /// - What: одна строка таблицы символов.
    /// - Dependencies: `symbolsTable`, `decodeSymbol`.
    package func symbol(id: String) throws -> CodeSymbol? {
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            "SELECT path, name, kind, start_line, end_line FROM \(symbolsTable) WHERE id = ? LIMIT 1",
            [id]
        ))
        return rows.first.flatMap(decodeSymbol)
    }

    /// Batch lookup for graph neighbors: one query instead of one per edge.
    /// - Input: `ids` — идентификаторы символов.
    /// - Output: найденные символы по id; пустой ввод — пустой словарь.
    /// - What: один запрос IN вместо запроса на каждое ребро.
    /// - Dependencies: `symbolsTable`.
    package func symbols(ids: [String]) throws -> [String: CodeSymbol] {
        guard !ids.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            """
            SELECT id, path, name, kind, start_line, end_line
            FROM \(symbolsTable) WHERE id IN (\(placeholders))
            """,
            ids
        ))
        var result: [String: CodeSymbol] = [:]
        for row in rows {
            guard let id = row[0] as? String,
                  let path = row[1] as? String,
                  let name = row[2] as? String,
                  let kind = row[3] as? String,
                  let start = intValue(row[4]),
                  let end = intValue(row[5]) else { continue }
            result[id] = CodeSymbol(
                path: path,
                name: name,
                kind: kind,
                startLine: start,
                endLine: end
            )
        }
        return result
    }

    /// The symbol row plus the file state it was indexed from, in one call, so
    /// `read_symbol` can check the hash before returning a single line.
    /// - Input: `id` — идентификатор символа.
    /// - Output: символ и состояние его файла или nil.
    /// - What: связка для `read_symbol`, чтобы сверить хэш файла.
    /// - Dependencies: `symbol(id:)`, `fileState(path:)`.
    package func fileStateForSymbol(id: String) throws -> (CodeSymbol, CodeIndexFileState)? {
        guard let symbol = try symbol(id: id),
              let state = try fileState(path: symbol.path) else { return nil }
        return (symbol, state)
    }

    /// Name search over active files. SQL narrows the candidates; ranking is
    /// done in Swift so it stays deterministic and testable.
    /// - Input: строка запроса и лимит.
    /// - Output: до `limit` символов по убыванию оценки.
    /// - What: SQL сужает кандидатов по каждому слову, ранжирует `CodeIndexQuery.score`.
    /// - Dependencies: `CodeIndexQuery`, `escapeLike`, `symbolsTable`, `filesTable`.
    package func search(query: String, limit: Int = 8) throws -> [CodeSymbol] {
        let terms = CodeIndexQuery.terms(query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        var seen = Set<String>()
        var candidates: [CodeSymbol] = []
        for term in terms {
            let pattern = "%\(escapeLike(term))%"
            let rows = try SQLiteSafeQuery.rows(db.prepare(
                """
                SELECT s.path, s.name, s.kind, s.start_line, s.end_line
                FROM \(symbolsTable) s
                JOIN \(filesTable) f ON f.path = s.path
                WHERE f.status = 'active'
                  AND (s.name_lower LIKE ? ESCAPE '\\' OR lower(s.path) LIKE ? ESCAPE '\\')
                LIMIT 200
                """,
                [pattern, pattern]
            ))
            for row in rows {
                guard let symbol = decodeSymbol(row) else { continue }
                guard seen.insert(symbol.id).inserted else { continue }
                candidates.append(symbol)
            }
        }
        return candidates
            .map { (symbol: $0, score: CodeIndexQuery.score($0, terms: terms)) }
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.symbol.path != $1.symbol.path { return $0.symbol.path < $1.symbol.path }
                return $0.symbol.startLine < $1.symbol.startLine
            }
            .prefix(limit)
            .map(\.symbol)
    }

    // MARK: - Edges

    /// Edges touching any of the ids. Unresolved edges are not persisted, and
    /// the flag is kept explicit so a caller cannot accidentally opt into
    /// placeholders that do not exist.
    /// - Input: идентификаторы символов и флаг неразрешённых рёбер.
    /// - Output: рёбра, касающиеся любого из id.
    /// - What: выборка рёбер в обе стороны.
    /// - Dependencies: `edgesTable`.
    package func edges(touching ids: [String], includeUnresolved: Bool = false) throws -> [CodeEdge] {
        guard !ids.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        var sql = """
            SELECT from_id, to_id, kind, confidence FROM \(edgesTable)
            WHERE (from_id IN (\(placeholders)) OR to_id IN (\(placeholders)))
            """
        if !includeUnresolved {
            sql += " AND confidence != 'unresolved'"
        }
        let rows = try SQLiteSafeQuery.rows(db.prepare(sql, ids + ids))
        return rows.compactMap { row in
            guard let from = row[0] as? String,
                  let to = row[1] as? String,
                  let kind = (row[2] as? String).flatMap(CodeEdgeKind.init(rawValue:)),
                  let confidence = (row[3] as? String).flatMap(CodeEdgeConfidence.init(rawValue:)) else {
                return nil
            }
            return CodeEdge(from: from, to: to, kind: kind, confidence: confidence)
        }
    }

    /// - Input: `edges` — новый полный граф.
    /// - Output: нет.
    /// - What: заменяет все рёбра одной транзакцией.
    /// - Dependencies: `edgesTable`.
    package func replaceEdges(_ edges: [CodeEdge]) throws {
        try db.transaction {
            try db.run("DELETE FROM \(edgesTable)")
            let statement = try db.prepare(
                "INSERT OR REPLACE INTO \(edgesTable) (from_id, to_id, kind, confidence) VALUES (?, ?, ?, ?)"
            )
            for edge in edges {
                try statement.run([
                    edge.from,
                    edge.to,
                    edge.kind.rawValue,
                    edge.confidence.rawValue
                ])
            }
        }
    }

    /// - Input: нет.
    /// - Output: число файлов, устаревших файлов, символов и рёбер.
    /// - What: четыре COUNT для статуса индекса.
    /// - Dependencies: `scalarInt`.
    package func counts() throws -> CodeIndexCounts {
        let files = try scalarInt("SELECT COUNT(*) FROM \(filesTable)")
        let stale = try scalarInt("SELECT COUNT(*) FROM \(filesTable) WHERE status = 'stale'")
        let symbols = try scalarInt("SELECT COUNT(*) FROM \(symbolsTable)")
        let edges = try scalarInt("SELECT COUNT(*) FROM \(edgesTable)")
        return CodeIndexCounts(files: files, staleFiles: stale, symbols: symbols, edges: edges)
    }

    // MARK: - Helpers

    /// - Input: SQL с одним числовым столбцом.
    /// - Output: значение первой строки или 0.
    /// - What: скалярный запрос.
    /// - Dependencies: `SQLiteSafeQuery`, `intValue`.
    private func scalarInt(_ sql: String) throws -> Int {
        let rows = try SQLiteSafeQuery.rows(db.prepare(sql))
        return rows.first.flatMap { intValue($0.first ?? nil) } ?? 0
    }

    /// - Input: строка таблицы символов (path, name, kind, start, end).
    /// - Output: символ или nil при неполной строке.
    /// - What: разбор строки результата.
    /// - Dependencies: `intValue`.
    private func decodeSymbol(_ row: [Binding?]) -> CodeSymbol? {
        guard row.count >= 5,
              let path = row[0] as? String,
              let name = row[1] as? String,
              let kind = row[2] as? String,
              let start = intValue(row[3]),
              let end = intValue(row[4]) else { return nil }
        return CodeSymbol(path: path, name: name, kind: kind, startLine: start, endLine: end)
    }

    /// - Input: значение SQLite.
    /// - Output: целое или nil.
    /// - What: принимает Int64, Int и Double.
    /// - Dependencies: нет.
    private func intValue(_ value: Binding?) -> Int? {
        if let value = value as? Int64 { return Int(value) }
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        return nil
    }

    /// - Input: значение SQLite.
    /// - Output: Double или nil.
    /// - What: принимает Double, Int64 и Int.
    /// - Dependencies: нет.
    private func doubleValue(_ value: Binding?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int64 { return Double(value) }
        if let value = value as? Int { return Double(value) }
        return nil
    }

    /// Escapes SQL LIKE wildcards so a query for `a_b` cannot match `axb`.
    /// - Input: строка поиска.
    /// - Output: строка с экранированными `\`, `%` и `_`.
    /// - What: экранирование для LIKE … ESCAPE.
    /// - Dependencies: нет.
    private func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}

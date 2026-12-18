import Foundation
import Synchronization
import SQLite
import MyCoderCore

/// Checklist (todos) storage as rows in the SINGLE global database under the
/// project's namespace.
///
/// Директива владельца 2026-12-13: `<project>/.mycoder/todos.json` больше не
/// существует. Проектный чат пишет в namespace проекта; чат без проекта
/// изолируется namespace-ом своей сессии (как раньше изолировался каталогом).
package enum ProjectTodoStore {
    private static let lock = NSLock()
    /// Отдельный замок кэша DDL: сброс кэша (после DROP namespace) не ждёт
    /// `lock`, который держат на время записи в базу.
    private static let ensuredSchemaKeys = Mutex<Set<String>>([])
    /// - Input: `projectPath`, `sessionID`, `isProjectless`.
    /// - Output: owner-ключ namespace.
    /// - What: projectless-сессия изолируется по id, иначе проект.
    /// - Dependencies: `IdentifierNormalization`
    package static func namespaceID(projectPath: String,
                            sessionID: String?,
                            isProjectless: Bool) -> String {
        if isProjectless, let sessionID, !sessionID.isEmpty {
            return "session:\(sessionID)"
        }
        return IdentifierNormalization.projectID(for: projectPath)
    }

    /// - Input: `projectPath`, `sessionID`, `isProjectless`.
    /// - Output: `<prefix>_todos` для основной БД.
    /// - What: строит имя таблицы по namespace-владельцу.
    /// - Dependencies: `ProjectTableNamespace`
    package static func tableName(projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool) -> String {
        let prefix = ProjectTableNamespace.tablePrefix(
            projectID: namespaceID(projectPath: projectPath,
                                   sessionID: sessionID,
                                   isProjectless: isProjectless)
        )
        return "\(prefix)_todos"
    }

    /// - Input: `projectPath`, `sessionID`, `isProjectless`, `database`.
    /// - Output: элементы чеклиста словарями.
    /// - What: читает строки таблицы по позиции.
    /// - Dependencies: `DatabaseManager`, `SQLiteSafeQuery`
    package static func loadItems(projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool,
                          database: DatabaseManager = .shared) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return loadItemsUnlocked(projectPath: projectPath, sessionID: sessionID,
                                 isProjectless: isProjectless, database: database)
    }

    /// - Input: `projectPath`, `sessionID`, `isProjectless`, `database`.
    /// - Output: элементы чеклиста словарями.
    /// - What: то же, что loadItems, вызывающему нужен lock.
    /// - Dependencies: `DatabaseManager`, `SQLiteSafeQuery`
    private static func loadItemsUnlocked(projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool,
                          database: DatabaseManager = .shared) -> [[String: Any]] {
        guard let db = database.db else { return [] }
        let table = tableName(projectPath: projectPath,
                              sessionID: sessionID,
                              isProjectless: isProjectless)
        guard AppLog.attempt("Prepare checklist table \(table)", {
            try ensureSchema(db: db, table: table)
        }) != nil else { return [] }
        guard let rows = AppLog.attempt("Load checklist \(table)", {
            try SQLiteSafeQuery.rows(db.prepare(
                "SELECT item_json FROM \(table) ORDER BY position"
            ))
        }) else { return [] }
        return rows.compactMap { row in
            guard let json = row[0] as? String,
                  let data = json.data(using: .utf8),
                  let object = AppLog.attempt("Decode checklist item in \(table)", {
                      try JSONSerialization.jsonObject(with: data)
                  }) else {
                return nil
            }
            return object as? [String: Any]
        }
    }

    /// - Input: `items`, `projectPath`, `sessionID`, `isProjectless`, `database`.
    /// - Output: нет (throws при ошибке записи).
    /// - What: атомарно заменяет строки чеклиста.
    /// - Dependencies: `DatabaseManager`
    package static func saveItems(_ items: [[String: Any]],
                          projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool,
                          database: DatabaseManager = .shared) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveItemsUnlocked(items, projectPath: projectPath, sessionID: sessionID,
                              isProjectless: isProjectless, database: database)
    }

    /// - Input: `items`, `projectPath`, `sessionID`, `isProjectless`, `database`.
    /// - Output: нет (throws при ошибке записи).
    /// - What: то же, что saveItems, вызывающему нужен lock.
    /// - Dependencies: `DatabaseManager`
    private static func saveItemsUnlocked(_ items: [[String: Any]],
                          projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool,
                          database: DatabaseManager = .shared) throws {
        guard let db = database.db else { return }
        let table = tableName(projectPath: projectPath,
                              sessionID: sessionID,
                              isProjectless: isProjectless)
        try ensureSchema(db: db, table: table)
        let encoded: [String] = try items.map { item in
            let data = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys])
            guard let json = String(data: data, encoding: .utf8) else {
                throw NSError(domain: "ProjectTodoStore", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "todo item is not valid UTF-8 JSON"])
            }
            return json
        }
        try db.transaction {
            try db.run("DELETE FROM \(table)")
            let insert = try db.prepare(
                "INSERT INTO \(table) (position, item_json) VALUES (?, ?)")
            for (position, json) in encoded.enumerated() {
                try insert.run([position, json])
            }
        }
    }

    /// - Input: `projectPath`, `sessionID`, `isProjectless`, `database`.
    /// - Output: нет.
    /// - What: удаляет строки чеклиста namespace.
    /// - Dependencies: `DatabaseManager`
    package static func clear(projectPath: String,
                      sessionID: String?,
                      isProjectless: Bool,
                      database: DatabaseManager = .shared) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = database.db else { return }
        let table = tableName(projectPath: projectPath,
                              sessionID: sessionID,
                              isProjectless: isProjectless)
        AppLog.attempt("Clear checklist \(table)") { try db.run("DELETE FROM \(table)") }
    }

    /// - Input: id удалённого чата, `database`.
    /// - Output: нет.
    /// - What: удаляет таблицу чеклиста чата без проекта (`session:<id>`);
    ///   у проектного чата такой таблицы нет — тогда вызов ничего не делает.
    ///   Без этого таблицы удалённых чатов копились в базе.
    /// - Dependencies: `DatabaseManager`, `ensuredSchemaKeys`
    package static func dropSessionTable(sessionID: String,
                                 database: DatabaseManager = .shared) {
        guard !sessionID.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db = database.db else { return }
        let table = tableName(projectPath: "", sessionID: sessionID, isProjectless: true)
        AppLog.attempt("Drop checklist table \(table)") { try db.run("DROP TABLE IF EXISTS \(table)") }
        let schemaKey = "\(ObjectIdentifier(db))|\(table)"
        _ = ensuredSchemaKeys.withLock { $0.remove(schemaKey) }
    }

    /// - Input: `db`, `table`.
    /// - Output: нет (throws при ошибке DDL).
    /// - What: создаёт таблицу один раз на соединение.
    /// - Dependencies: `createTable`, `ensuredSchemaKeys`
    package static func ensureSchema(db: Connection, table: String) throws {
        let schemaKey = "\(ObjectIdentifier(db))|\(table)"
        let ensured = ensuredSchemaKeys.withLock { $0.contains(schemaKey) }
        if ensured { return }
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
                position INTEGER PRIMARY KEY NOT NULL,
                item_json TEXT NOT NULL
            )
            """)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: забывает кэш DDL: после DROP namespace таблицу надо создать
    ///   заново, иначе запись падает «no such table» до перезапуска.
    /// - Dependencies: `ensuredSchemaKeys`
    package static func resetSchemaCache() {
        ensuredSchemaKeys.withLock { $0.removeAll() }
    }
}

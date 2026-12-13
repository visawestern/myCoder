import Foundation
import SQLite

/// Checklist (todos) storage as rows in the SINGLE global database under the
/// project's namespace.
///
/// Директива владельца 2026-12-13: `<project>/.mycoder/todos.json` больше не
/// существует. Проектный чат пишет в namespace проекта; чат без проекта
/// изолируется namespace-ом своей сессии (как раньше изолировался каталогом).
enum ProjectTodoStore {
    private static let lock = NSLock()
    private static var ensuredSchemaKeys: Set<String> = []
    static func namespaceID(projectPath: String,
                            sessionID: String?,
                            isProjectless: Bool) -> String {
        if isProjectless, let sessionID, !sessionID.isEmpty {
            return "session:\(sessionID)"
        }
        return IdentifierNormalization.projectID(for: projectPath)
    }

    static func tableName(projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool) -> String {
        let prefix = ProjectTableNamespace.tablePrefix(
            projectID: namespaceID(projectPath: projectPath,
                                   sessionID: sessionID,
                                   isProjectless: isProjectless)
        )
        return "\(prefix)_todos"
    }

    static func loadItems(projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool,
                          database: DatabaseManager = .shared) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return loadItemsUnlocked(projectPath: projectPath, sessionID: sessionID,
                                 isProjectless: isProjectless, database: database)
    }

    private static func loadItemsUnlocked(projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool,
                          database: DatabaseManager = .shared) -> [[String: Any]] {
        guard let db = database.db else { return [] }
        let table = tableName(projectPath: projectPath,
                              sessionID: sessionID,
                              isProjectless: isProjectless)
        guard (try? ensureSchema(db: db, table: table)) != nil else { return [] }
        guard let rows = try? SQLiteSafeQuery.rows(db.prepare(
            "SELECT item_json FROM \(table) ORDER BY position"
        )) else { return [] }
        return rows.compactMap { row in
            guard let json = row[0] as? String,
                  let data = json.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) else {
                return nil
            }
            return object as? [String: Any]
        }
    }

    static func saveItems(_ items: [[String: Any]],
                          projectPath: String,
                          sessionID: String?,
                          isProjectless: Bool,
                          database: DatabaseManager = .shared) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveItemsUnlocked(items, projectPath: projectPath, sessionID: sessionID,
                              isProjectless: isProjectless, database: database)
    }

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

    static func clear(projectPath: String,
                      sessionID: String?,
                      isProjectless: Bool,
                      database: DatabaseManager = .shared) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = database.db else { return }
        let table = tableName(projectPath: projectPath,
                              sessionID: sessionID,
                              isProjectless: isProjectless)
        _ = try? db.run("DELETE FROM \(table)")
    }

    static func ensureSchema(db: Connection, table: String) throws {
        let schemaKey = "\(ObjectIdentifier(db))|\(table)"
        if ensuredSchemaKeys.contains(schemaKey) { return }
        try db.execute("""
            CREATE TABLE IF NOT EXISTS \(table) (
                position INTEGER PRIMARY KEY NOT NULL,
                item_json TEXT NOT NULL
            )
            """)
        ensuredSchemaKeys.insert(schemaKey)
    }
}

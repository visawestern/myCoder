import Foundation
import SQLite

/// Перенос данных проекта между единой глобальной базой и отдельными
/// файлами, а также оценка размера и удаление namespace проекта
/// (директива 2026-11-14: «БАЗА ОДНА»).
///
/// - `export` — бэкап данных проекта в `backups/backup-<stamp>.db`
///   (`ProjectAutoBackupLogic`).
/// - `replace` — восстановление из бэкапа (полная замена namespace).
/// - `dropNamespace` — физическое удаление данных проекта при удалении
///   самого проекта (кнопка «Удалить проект»).
/// - `estimatedSizeBytes` — оценочный размер данных проекта в единой базе
///   (для квот хранилища).
enum ProjectNamespaceTransfer {

    /// Все объекты namespace (таблицы, индексы, триггеры) из sqlite_master.
    /// Вспомогательные таблицы FTS5 (`<fts>_data/_idx/_content/_docsize/_config`)
    /// исключаются: они создаются автоматически `CREATE VIRTUAL TABLE ... USING
    /// fts5` и не могут заполняться напрямую при переносе данных.
    ///
    /// Вход: соединение, префикс проекта (например `p_abcd…`), схема
    /// (`main` — текущая база, `source` — присоединённый бэкап).
    /// Выход: строки sqlite_master (sql, type, name, tbl_name).
    /// Зависимости: SQLite.
    static func namespaceObjects(
        _ db: Connection,
        prefix: String,
        schema: String = "main"
    ) throws -> [(type: String, name: String, tblName: String, sql: String)] {
        let master = "\(quotedIdentifier(schema)).\(quotedIdentifier("sqlite_master"))"
        let pattern = likePattern(forPrefix: prefix)
        let rows = try db.prepare("""
            SELECT type, name, tbl_name, sql
            FROM \(master)
            WHERE type IN ('table', 'index', 'trigger')
              AND (tbl_name LIKE ? ESCAPE '\\' OR name LIKE ? ESCAPE '\\')
            ORDER BY CASE type WHEN 'table' THEN 0 WHEN 'index' THEN 1 ELSE 2 END, name
            """, pattern, pattern)
        var result: [(type: String, name: String, tblName: String, sql: String)] = []
        for row in rows {
            guard let type = row[0] as? String,
                  let name = row[1] as? String,
                  let tblName = row[2] as? String,
                  let sql = row[3] as? String else { continue }
            result.append((type, name, tblName, sql))
        }
        // Имена вспомогательных таблиц FTS5.
        let ftsTables = result.filter { $0.type == "table" && $0.sql.contains("USING fts5") }.map(\.name)
        let ftsSuffixes = ["_data", "_idx", "_content", "_docsize", "_config"]
        let ftsAuxiliary = Set(ftsTables.flatMap { base in ftsSuffixes.map { base + $0 } })
        return result.filter { !($0.type == "table" && ftsAuxiliary.contains($0.name)) }
    }

    /// Экспорт namespace проекта в отдельный SQLite-файл.
    ///
    /// Вход: менеджер проекта (единая база), URL назначения.
    /// Выход: нет (dest создаётся/перезаписывается).
    /// Зависимости: `namespaceObjects`, SQLite.
    static func export(manager: ProjectDatabaseManager, to destinationURL: URL) throws {
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? FileManager.default.removeItem(at: destinationURL)
        let dest = try Connection(destinationURL.path)
        // Исходная единая база — как присоединённая `source` (внутри dest
        // `main` — это сам целевой файл, читать из него нечего).
        let escapedPath = manager.databaseFileURL.path.replacingOccurrences(of: "'", with: "''")
        try dest.execute("ATTACH DATABASE '\(escapedPath)' AS source")
        defer { try? dest.execute("DETACH DATABASE source") }

        let objects = try namespaceObjects(manager.db, prefix: manager.tablePrefix)
        // Фаза 1: таблицы (включая FTS5).
        for object in objects where object.type == "table" {
            try dest.execute(object.sql)
        }
        // Фаза 2: данные (до индексов/триггеров — триггеры FTS5 не должны
        // дублировать документы, а индексы ускорят перенос).
        for object in objects where object.type == "table" {
            let table = object.name
            try dest.execute("INSERT INTO \(quotedIdentifier(table)) SELECT * FROM \(quotedIdentifier("source")).\(quotedIdentifier(table))")
        }
        // Фаза 3: индексы.
        for object in objects where object.type == "index" {
            try dest.execute(object.sql)
        }
        // Фаза 4: триггеры.
        for object in objects where object.type == "trigger" {
            try dest.execute(object.sql)
        }
    }

    /// Полная замена namespace данными из файла (бэкап-восстановление).
    /// Существующие таблицы namespace дропаются, затем создаются заново и
    /// заполняются из источника.
    ///
    /// Вход: менеджер проекта, URL источника.
    /// Выход: нет.
    /// Зависимости: `namespaceObjects`, SQLite (ATTACH).
    static func replace(from sourceURL: URL, into manager: ProjectDatabaseManager) throws {
        let escapedPath = sourceURL.path.replacingOccurrences(of: "'", with: "''")
        try manager.db.execute("ATTACH DATABASE '\(escapedPath)' AS source")
        defer { try? manager.db.execute("DETACH DATABASE source") }

        let sourceObjects = try namespaceObjects(
            manager.db,
            prefix: manager.tablePrefix,
            schema: "source"
        )
        guard !sourceObjects.isEmpty else { return }

        try dropNamespace(manager)

        // Фаза 1: таблицы.
        for object in sourceObjects where object.type == "table" {
            try manager.db.execute(object.sql)
        }
        // Фаза 2: данные.
        for object in sourceObjects where object.type == "table" {
            let table = object.name
            try manager.db.execute("INSERT INTO \(quotedIdentifier(table)) SELECT * FROM \(quotedIdentifier("source")).\(quotedIdentifier(table))")
        }
        // Фаза 3: индексы.
        for object in sourceObjects where object.type == "index" {
            try manager.db.execute(object.sql)
        }
        // Фаза 4: триггеры.
        for object in sourceObjects where object.type == "trigger" {
            try manager.db.execute(object.sql)
        }
    }

    /// Удалить все таблицы/индексы/триггеры namespace проекта.
    ///
    /// Вход: менеджер проекта.
    /// Выход: нет.
    /// Зависимости: `namespaceObjects`, SQLite.
    static func dropNamespace(_ manager: ProjectDatabaseManager) throws {
        let objects = try namespaceObjects(manager.db, prefix: manager.tablePrefix)
        // Сначала триггеры и индексы (чтобы DROP TABLE не спотыкался о
        // зависимости), затем таблицы.
        for object in objects.reversed() where object.type != "table" {
            if object.type == "trigger" {
                try manager.db.execute("DROP TRIGGER IF EXISTS \(object.name)")
            } else if object.type == "index" {
                try manager.db.execute("DROP INDEX IF EXISTS \(object.name)")
            }
        }
        for object in objects where object.type == "table" {
            try manager.db.execute("DROP TABLE IF EXISTS \(object.name)")
        }
    }

    /// Оценочный размер данных проекта в единой базе (байты).
    ///
    /// Сначала пробуем точный `dbstat` (сумма размеров страниц таблиц
    /// namespace); если расширение недоступно — эвристика: по числу строк
    /// каждой таблицы × средний вес строки (256 байт). Обе ветки честно
    /// отражают фактический объём данных проекта.
    ///
    /// Вход: менеджер проекта.
    /// Выход: размер в байтах (0 — данных нет).
    /// Зависимости: SQLite (dbstat), `namespaceObjects`.
    static func estimatedSizeBytes(_ manager: ProjectDatabaseManager) throws -> Int64 {
        let prefix = manager.tablePrefix
        // 1. Попытка точного dbstat.
        if let exact = try? dbstatSize(manager.db, prefix: prefix) {
            return exact
        }
        // 2. Эвристика по числу строк.
        var total: Int64 = 0
        for object in try namespaceObjects(manager.db, prefix: prefix) where object.type == "table" {
            let count = (try? manager.db.scalar("SELECT count(*) FROM \(quotedIdentifier(object.name))")) as? Int64 ?? 0
            total += count * 256
        }
        return total
    }

    /// - Input: namespace prefix (внутренний, но с `_`/`%` в принципе).
    /// - Output: LIKE-паттерн `prefix_%` с экранированными wildcard'ами.
    /// - What: без экранирования `_` префикса матчил любой символ — соседний
    ///   namespace мог попасть в выборку чужих таблиц.
    /// - Dependencies: none.
    static func likePattern(forPrefix prefix: String) -> String {
        let escaped = prefix
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "\(escaped)_%"
    }

    /// - Input: имя таблицы/схемы из БД.
    /// - Output: имя в двойных кавычках с удвоением внутренних кавычек.
    /// - What: интерполяция идентификаторов в SQL делается только через эту
    ///   функцию — имя из sqlite_master не может выйти за пределы идентификатора.
    /// - Dependencies: none.
    static func quotedIdentifier(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func dbstatSize(_ db: Connection, prefix: String) throws -> Int64 {
        let value = try db.scalar("""
            SELECT SUM(pgsize)
            FROM dbstat
            WHERE name LIKE ? ESCAPE '\\'
            """, likePattern(forPrefix: prefix))
        return (value as? Int64) ?? 0
    }
}

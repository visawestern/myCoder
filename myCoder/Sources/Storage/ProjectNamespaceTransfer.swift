import Foundation
import SQLite
import MyCoderCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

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
package enum ProjectNamespaceTransfer {

    /// Все объекты namespace (таблицы, индексы, триггеры) из sqlite_master.
    /// Вспомогательные таблицы FTS5 (`<fts>_data/_idx/_content/_docsize/_config`)
    /// исключаются: они создаются автоматически `CREATE VIRTUAL TABLE ... USING
    /// fts5` и не могут заполняться напрямую при переносе данных.
    ///
    /// Вход: соединение, префикс проекта (например `p_abcd…`), схема
    /// (`main` — текущая база, `source` — присоединённый бэкап).
    /// Выход: строки sqlite_master (sql, type, name, tbl_name).
    /// - What: перечисляет объекты namespace в порядке
    ///   таблицы→индексы→триггеры, исключая FTS5-вспомогательные таблицы.
    /// Зависимости: SQLite.
    package static func namespaceObjects(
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
    /// Выход: нет (dest создаётся/перезаписывается атомарно: временный файл
    /// переименовывается только после полной успешной копии — F-R5-5).
    /// Зависимости: `namespaceObjects`, SQLite.
    /// - Input: `manager` — ProjectDatabaseManager, `destinationURL` — URL
    /// - Output: нет
    /// - What: Экспорт namespace проекта в отдельный SQLite-файл.
    /// - Dependencies: `ProjectDatabaseManager`, `FileManager.default`, `ObjCBool`, `ProjectNamespaceTransfer`, `NSLocalizedDescriptionKey`, `Connection`
    package static func export(manager: ProjectDatabaseManager, to destinationURL: URL) throws {
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: destinationURL.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            throw NSError(
                domain: "ProjectNamespaceTransfer", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "backup destination is a directory: \(destinationURL.path)"])
        }
        // Атомарно: пишем во временный файл рядом; частичный файл никогда не
        // становится назначением (раньше он оставался самым свежим бэкапом
        // и restoreLatestBackup выбирал именно его).
        let tempURL = destinationURL.appendingPathExtension("tmp-\(UUID().uuidString)")
        // Временный файл с новым UUID заранее не существует; после переноса его
        // уже нет, а оставшийся после ошибки удаляется — сбой удаления виден в логе.
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                AppLog.attempt("Delete temporary backup \(tempURL.lastPathComponent)") {
                    try FileManager.default.removeItem(at: tempURL)
                }
            }
        }
        do {
            let dest = try Connection(tempURL.path)
            try copySnapshot(from: manager.databaseFileURL, prefix: manager.tablePrefix, to: dest)
            // Закрываем SQLite до публикации файла.
        }
        try publishBackup(tempURL, destinationURL)
    }

    /// - Input: the staging file and final file in the same directory.
    /// - Output: success or POSIX publication error.
    /// - What: replaces the final entry in one operation, without removing it first.
    /// - Dependencies: rename, errno.
    static func publishBackup(_ staged: URL, _ destination: URL) throws {
        guard rename(staged.path, destination.path) == 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    /// - Input: source file URL, its project prefix, and a private staging connection.
    /// - Output: copied namespace, without an attached source on success.
    /// - What: reads the catalog and all data from one committed SQLite snapshot.
    /// - Dependencies: SQLite, namespaceObjects, rebuildFTS.
    static func copySnapshot(from sourceURL: URL, prefix: String, to dest: Connection) throws {
        // В staging main — новый файл; источник открываем только для чтения, без создания.
        try dest.run("ATTACH DATABASE ? AS source", sourceURL.absoluteString + "?mode=ro")
        try dest.transaction(.deferred) {
            // Чтение sqlite_master закрепляет снимок source для всех SELECT,
            // даже когда другое соединение продолжает писать в WAL.
            let objects = try namespaceObjects(dest, prefix: prefix, schema: "source")
            let tables = objects.filter { $0.type == "table" }
            let tableNames = Set(tables.map(\.name))
            guard tableNames.contains("\(prefix)_sessions"), tableNames.contains("\(prefix)_messages") else {
                throw NSError(domain: "ProjectNamespaceTransfer", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "backup source is missing required project tables"])
            }
            for table in tables {
                try dest.execute(table.sql)
            }
            for table in tables {
                let name = quotedIdentifier(table.name)
                let source = "\(quotedIdentifier("source")).\(name)"
                // FTS использует rowid сообщения. Не перенумеровываем ни
                // сообщения, ни индекс при наличии пропусков после удалений.
                if table.name == "\(prefix)_messages" || table.sql.contains("USING fts5") {
                    let columns = try columnNames(of: table.name, schema: "source", in: dest)
                    let list = (["rowid"] + columns.map(quotedIdentifier)).joined(separator: ", ")
                    try dest.execute("INSERT INTO \(name) (\(list)) SELECT \(list) FROM \(source)")
                } else {
                    try dest.execute("INSERT INTO \(name) SELECT * FROM \(source)")
                }
            }
            for object in objects where object.type == "index" || object.type == "trigger" {
                try dest.execute(object.sql)
            }
            try rebuildFTS(on: dest, objects: objects)
        }
        try dest.execute("DETACH DATABASE source")
    }

    /// Перестраивает FTS5-индексы из контент-таблиц после копирования
    /// (F-R5-8): INSERT … SELECT * перенумеровывал rowid FTS независимо от
    /// messages, и поиск джойнил чужие строки.
    /// - Input: `db` — Connection, `objects` — [(type: String, name: String, tblName: String, sql: String)]
    /// - Output: нет
    /// - What: Перестраивает FTS5-индексы из контент-таблиц после копирования (F-R5-8): INSERT … SELECT * перенумеровывал rowid FTS независимо от messages, и поиск джойнил чужие строки.
    /// - Dependencies: `Connection`, `USING`, `INSERT`, `INTO`, `VALUES`
    private static func rebuildFTS(
        on db: Connection,
        objects: [(type: String, name: String, tblName: String, sql: String)]
    ) throws {
        for object in objects where object.type == "table" && object.sql.contains("USING fts5") {
            try db.execute("INSERT INTO \(quotedIdentifier(object.name))(\(quotedIdentifier(object.name))) VALUES('rebuild')")
        }
    }

    /// Полная замена namespace данными из файла (бэкап-восстановление).
    /// Транзакционно (F-R5-3): drop, схема и копирование в одной транзакции —
    /// битый/обрезанный бэкап откатывается, живой namespace остаётся цел.
    ///
    /// Схема строится только самим приложением (`createSchema`), из бэкапа
    /// переносятся лишь строки общих колонок (аудит 2026-12-11, F39): SQL из
    /// `sqlite_master` файла бэкапа больше не исполняется, поэтому изменённый
    /// бэкап не может подсунуть триггер или второй оператор, который тронет
    /// данные других проектов в единой базе. FTS заполняется триггерами
    /// приложения при вставке сообщений, rowid совпадают с `messages`.
    ///
    /// - Input: менеджер проекта, URL источника.
    /// - Output: нет.
    /// - What: заменяет данные namespace строками из бэкапа.
    /// - Dependencies: `namespaceObjects`, `dropNamespace`, `copyRows`,
    ///   `ProjectDatabaseManager.createSchema`, `ProjectSideTableSchema`,
    ///   SQLite (ATTACH).
    package static func replace(from sourceURL: URL, into manager: ProjectDatabaseManager) throws {
        let escapedPath = sourceURL.path.replacingOccurrences(of: "'", with: "''")
        try manager.db.execute("ATTACH DATABASE '\(escapedPath)' AS source")
        defer {
            AppLog.attempt("Detach backup database") { try manager.db.execute("DETACH DATABASE source") }
        }

        let sourceObjects = try namespaceObjects(
            manager.db,
            prefix: manager.tablePrefix,
            schema: "source"
        )
        // Validate before the transaction, including zero matching objects:
        // an empty file or another project's namespace is not a successful restore.
        let sourceTables = Set(sourceObjects.filter {
            $0.type == "table" && !$0.sql.contains("USING fts5")
        }.map(\.name))
        for required in ["sessions", "messages"] {
            let requiredName = manager.tableName(base: required)
            guard sourceTables.contains(requiredName) else {
                throw NSError(
                    domain: "ProjectNamespaceTransfer", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "backup is missing required table \(required)"])
            }
        }

        // Откат транзакции может вернуть или убрать таблицы: кэш DDL
        // сбрасываем при любом исходе.
        defer { ProjectSideTableSchema.resetCaches() }
        try manager.db.transaction {
            try dropNamespace(manager)
            try manager.createSchema()
            // Чеклист, снимки, индекс файлов и кодграф — тоже таблицы
            // namespace (с 2026-12-13); без них строки бэкапа не копировались.
            try ProjectSideTableSchema.createAll(db: manager.db, tablePrefix: manager.tablePrefix)
            let ownTables = try namespaceObjects(manager.db, prefix: manager.tablePrefix)
                .filter { $0.type == "table" && !$0.sql.contains("USING fts5") }
            for table in ownTables where sourceTables.contains(table.name) {
                try copyRows(of: table.name, in: manager.db)
            }
        }
    }

    /// - Input: соединение с присоединённой схемой `source`, имя таблицы,
    ///   которая есть и в `main`, и в `source`.
    /// - Output: нет.
    /// - What: копирует строки по общим колонкам; имена колонок берутся из
    ///   `PRAGMA table_info` и всегда экранируются.
    /// - Dependencies: SQLite, `columnNames`, `quotedIdentifier`.
    private static func copyRows(of table: String, in db: Connection) throws {
        let target = try columnNames(of: table, schema: "main", in: db)
        let available = Set(try columnNames(of: table, schema: "source", in: db))
        let shared = target.filter { available.contains($0) }
        guard !shared.isEmpty else { return }
        let columns = shared.map(quotedIdentifier).joined(separator: ", ")
        try db.run("""
            INSERT INTO \(quotedIdentifier("main")).\(quotedIdentifier(table)) (\(columns))
            SELECT \(columns) FROM \(quotedIdentifier("source")).\(quotedIdentifier(table))
            """)
    }

    /// - Input: имя таблицы, схема (`main`/`source`), соединение.
    /// - Output: имена колонок в порядке объявления.
    /// - What: читает `PRAGMA <schema>.table_info`.
    /// - Dependencies: SQLite, `SQLiteSafeQuery`, `quotedIdentifier`.
    private static func columnNames(of table: String, schema: String, in db: Connection) throws -> [String] {
        let sql = "PRAGMA \(quotedIdentifier(schema)).table_info(\(quotedIdentifier(table)))"
        return try SQLiteSafeQuery.rows(db.prepare(sql)).compactMap { $0[1] as? String }
    }

    /// Удалить все таблицы/индексы/триггеры namespace проекта.
    ///
    /// Вход: менеджер проекта.
    /// Выход: нет.
    /// Зависимости: `namespaceObjects`, SQLite.
    /// - Input: `manager` — ProjectDatabaseManager
    /// - Output: нет
    /// - What: Удалить все таблицы/индексы/триггеры namespace проекта.
    /// - Dependencies: `ProjectDatabaseManager`, `DROP`, `TRIGGER`, `IF`, `EXISTS`, `INDEX`
    package static func dropNamespace(_ manager: ProjectDatabaseManager) throws {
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
        // Кэш DDL чеклиста/снимков/индекса/кодграфа считал таблицы созданными:
        // без сброса запись в них падала «no such table» до перезапуска.
        ProjectSideTableSchema.resetCaches()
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
    /// - Input: `manager` — ProjectDatabaseManager
    /// - Output: Int64
    /// - What: Оценочный размер данных проекта в единой базе (байты).
    /// - Dependencies: `ProjectDatabaseManager`, `SELECT`, `FROM`
    package static func estimatedSizeBytes(_ manager: ProjectDatabaseManager) throws -> Int64 {
        let prefix = manager.tablePrefix
        // 1. Попытка точного dbstat.
        do {
            return try dbstatSize(manager.db, prefix: prefix)
        } catch {
            // dbstat may be absent in this SQLite build: the row-count estimate follows.
        }
        // 2. Эвристика по числу строк.
        var total: Int64 = 0
        for object in try namespaceObjects(manager.db, prefix: prefix) where object.type == "table" {
            let value = AppLog.attempt("Count rows of \(object.name)") {
                try manager.db.scalar("SELECT count(*) FROM \(quotedIdentifier(object.name))")
            } ?? nil
            let count = value as? Int64 ?? 0
            total += count * 256
        }
        return total
    }

    /// - Input: namespace prefix (внутренний, но с `_`/`%` в принципе).
    /// - Output: LIKE-паттерн `prefix_%` с экранированными wildcard'ами.
    /// - What: без экранирования `_` префикса матчил любой символ — соседний
    ///   namespace мог попасть в выборку чужих таблиц.
    /// - Dependencies: none.
    package static func likePattern(forPrefix prefix: String) -> String {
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
    package static func quotedIdentifier(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// - Input: `db`; `prefix` — префикс имён.
    /// - Output: суммарный размер страниц по префиксу в байтах.
    /// - What: суммирует pgsize из dbstat по LIKE-шаблону.
    /// - Dependencies: SQLite (`dbstat`), `likePattern(forPrefix:)`.
    private static func dbstatSize(_ db: Connection, prefix: String) throws -> Int64 {
        let value = try db.scalar("""
            SELECT SUM(pgsize)
            FROM dbstat
            WHERE name LIKE ? ESCAPE '\\'
            """, likePattern(forPrefix: prefix))
        return (value as? Int64) ?? 0
    }
}

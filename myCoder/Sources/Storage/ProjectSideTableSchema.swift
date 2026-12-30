import Foundation
import SQLite
import MyCoderCore

/// Таблицы namespace проекта, которые заранее создаёт `ProjectDatabaseManager.createSchema`:
/// чеклист, снимки для отката, индекс файлов и кодграф (с 2026-12-13 они живут
/// в основной базе, а не в `<project>/.mycoder`).
///
/// Их DDL кэшируется по соединению, поэтому после DROP namespace (удаление
/// проекта, восстановление бэкапа) кэш надо сбросить, а при восстановлении —
/// создать таблицы до копирования строк, иначе строки бэкапа теряются.
package enum ProjectSideTableSchema {

    /// - Input: нет.
    /// - Output: нет.
    /// - What: сбрасывает кэши DDL всех четырёх хранилищ: следующая запись
    ///   снова выполнит `CREATE TABLE IF NOT EXISTS`.
    /// - Dependencies: `ProjectTodoStore`, `ProjectSnapshotManager`,
    ///   `ProjectFileIndexStore`, `CodeIndexStore`.
    package static func resetCaches() {
        ProjectTodoStore.resetSchemaCache()
        ProjectSnapshotManager.resetSchemaCache()
        ProjectFileIndexStore.resetSchemaCache()
        CodeIndexStore.resetSchemaCache()
    }

    /// - Input: соединение и префикс namespace (`p_<hex>`).
    /// - Output: нет (throws при ошибке DDL).
    /// - What: создаёт таблицы чеклиста, снимков, индекса файлов и кодграфа
    ///   без кэша (имена — как у самих хранилищ).
    /// - Dependencies: `ProjectTodoStore.createTable`,
    ///   `ProjectSnapshotManager.createTable`, `ProjectFileIndexStore.createTables`,
    ///   `CodeIndexStore.createSchemaUnlocked`.
    package static func createAll(db: Connection, tablePrefix: String) throws {
        try ProjectTodoStore.createTable(db: db, table: "\(tablePrefix)_todos")
        try ProjectSnapshotManager.createTable(db: db, table: "\(tablePrefix)_snapshots")
        try ProjectFileIndexStore.createTables(
            db: db,
            table: "\(tablePrefix)_file_index",
            meta: "\(tablePrefix)_file_index_meta"
        )
        try CodeIndexStore(db: db, tablePrefix: tablePrefix).createSchemaUnlocked()
    }
}

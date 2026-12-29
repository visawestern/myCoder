import Foundation
import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// TDD для `ProjectNamespaceTransfer` (единая база, директива 2026-11-14):
/// экспорт namespace в бэкап, восстановление, физическое удаление при
/// удалении проекта и оценка размера.
@MainActor
@Suite("Project namespace transfer — экспорт/импорт/дроп/размер", .serialized)
struct ProjectNamespaceTransferTests {

    private struct Env {
        let projectPath: String
        let home: URL
        let base: URL
    }

    private func makeEnv(name: String) throws -> Env {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-ns-\(name)-\(UUID().uuidString)")
        let projectDir = base.appendingPathComponent("proj")
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return Env(projectPath: projectDir.path, home: home, base: base)
    }

    private func seed(_ env: Env) throws -> ProjectDatabaseManager {
        let manager = try ProjectDatabaseManager.manager(
            forProjectPath: env.projectPath,
            homeDirectory: env.home
        )
        try manager.insertSession(id: "s1", title: "T", directory: env.projectPath)
        try manager.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "x")
        return manager
    }

    @Test("export создаёт файл бэкапа с данными проекта")
    func exportCreatesBackupFile() throws {
        let env = try makeEnv(name: "export")
        defer { try? FileManager.default.removeItem(at: env.base) }
        _ = try seed(env)

        let backupURL = env.base.appendingPathComponent("backup.db")
        let manager = try ProjectDatabaseManager.manager(
            forProjectPath: env.projectPath,
            homeDirectory: env.home
        )
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)

        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        let backupDB = try Connection(backupURL.path, readonly: true)
        let count = (try? backupDB.scalar("SELECT count(*) FROM \(manager.tableName(base: "sessions"))")) as? Int64 ?? 0
        #expect(count == 1)
    }

    @Test("replace rejects a valid SQLite file with no matching namespace without beginning a write transaction",
          arguments: [false, true])
    func replaceRejectsEmptyOrForeignNamespace(foreign: Bool) throws {
        let env = try makeEnv(name: "wrong-namespace")
        let adjacentProject = env.base.appendingPathComponent("other-project", isDirectory: true)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: env.projectPath)
            ProjectDatabaseManager.evictProject(projectPath: adjacentProject.path)
            try? FileManager.default.removeItem(at: env.base)
        }
        try FileManager.default.createDirectory(at: adjacentProject, withIntermediateDirectories: true)
        let selected = try seed(env)
        let adjacent = try ProjectDatabaseManager.manager(forProjectPath: adjacentProject.path, homeDirectory: env.home)
        try adjacent.insertSession(id: "s1", title: "Other project", directory: adjacentProject.path)

        let backupURL = env.base.appendingPathComponent("backup.db")
        if foreign {
            try ProjectNamespaceTransfer.export(manager: adjacent, to: backupURL)
        } else {
            let blank = try Connection(backupURL.path)
            try blank.execute("PRAGMA user_version = 1") // Real SQLite header, no namespace tables.
        }

        var statements: [String] = []
        var rejection: NSError?
        do {
            selected.db.trace { statements.append($0) }
            defer { selected.db.trace(nil) }
            do {
                try ProjectNamespaceTransfer.replace(from: backupURL, into: selected)
            } catch {
                rejection = error as NSError
            }
        }

        #expect(rejection?.domain == "ProjectNamespaceTransfer")
        #expect(rejection?.code == 2)
        #expect(rejection?.localizedDescription == "backup is missing required table sessions")
        let verbs = statements.compactMap { $0.split(whereSeparator: \.isWhitespace).first?.uppercased() }
        #expect(verbs.contains("SELECT"))
        #expect(verbs.contains("DETACH"))
        #expect(verbs.allSatisfy { ["ATTACH", "SELECT", "DETACH"].contains($0) })
        #expect(try selected.getAllSessions().map(\.title) == ["T"])
        #expect(try selected.countMessages(sessionId: "s1") == 1)
        #expect(try adjacent.getAllSessions().map(\.title) == ["Other project"])
    }

    @Test("replace rejects a missing required table without changing the project (F-R5-3)")
    func replaceRejectsMissingRequiredTable() throws {
        let env = try makeEnv(name: "rollback")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)

        let backupURL = env.base.appendingPathComponent("backup.db")
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)
        // A partial backup fails validation before replacing the live namespace.
        do {
            let backupDB = try Connection(backupURL.path)
            try backupDB.execute("DROP TABLE \(manager.tableName(base: "messages"))")
        }

        #expect(throws: (any Error).self) {
            try ProjectNamespaceTransfer.replace(from: backupURL, into: manager)
        }
        // The live namespace remains untouched.
        #expect(try manager.countMessages(sessionId: "s1") == 1)
        #expect(try manager.getAllSessions(includeArchived: true).map(\.id) == ["s1"])
    }

    @Test("replace from an older-schema backup restores missing columns (F-R5-3)")
    func replaceRestoresSchemaColumns() throws {
        let env = try makeEnv(name: "oldschema")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)

        let backupURL = env.base.appendingPathComponent("backup.db")
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)
        // Бэкап «от старой сборки»: у sessions нет session_goal.
        do {
            let backupDB = try Connection(backupURL.path)
            try backupDB.execute("ALTER TABLE \(manager.tableName(base: "sessions")) DROP COLUMN session_goal")
        }

        try ProjectNamespaceTransfer.replace(from: backupURL, into: manager)
        #expect(try manager.getAllSessions(includeArchived: true).map(\.id) == ["s1"])
    }

    @Test("replace не исполняет SQL из бэкапа: чужой триггер не попадает в базу (F39)")
    func replaceIgnoresBackupSchemaSQL() throws {
        let env = try makeEnv(name: "tampered")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)

        let backupURL = env.base.appendingPathComponent("backup.db")
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)
        let evil = manager.tableName(base: "evil")
        do {
            let backupDB = try Connection(backupURL.path)
            try backupDB.execute("""
                CREATE TRIGGER \(evil) AFTER INSERT ON \(manager.tableName(base: "sessions"))
                BEGIN DELETE FROM other_project_data; END
                """)
        }

        try ProjectNamespaceTransfer.replace(from: backupURL, into: manager)
        let triggers = (try? manager.db.scalar(
            "SELECT count(*) FROM sqlite_master WHERE type = 'trigger' AND name = ?", evil)) as? Int64
        #expect(triggers == 0)
        #expect(try manager.messageCount() == 1)
        // FTS заполняется триггерами приложения и совпадает с messages по rowid.
        #expect(try manager.searchMessages(query: "x") == ["m1"])
    }

    @Test("export refuses a directory destination and leaves no temp file (F-R5-5)")
    func exportRefusesDirectoryDestination() throws {
        let env = try makeEnv(name: "atomic")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)

        let destDir = env.base.appendingPathComponent("destdir")
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            try ProjectNamespaceTransfer.export(manager: manager, to: destDir)
        }
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: destDir.path, isDirectory: &isDir) && isDir.boolValue)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: env.base.path)
        #expect(!leftovers.contains { $0.contains(".tmp-") })
    }

    @Test("replace восстанавливает данные после dropNamespace")
    func replaceRestoresAfterDrop() throws {
        let env = try makeEnv(name: "replace")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)

        let backupURL = env.base.appendingPathComponent("backup.db")
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)

        // «Потеря» данных: дроп namespace.
        try ProjectNamespaceTransfer.dropNamespace(manager)
        #expect(!ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))

        // Восстановление.
        try ProjectNamespaceTransfer.replace(from: backupURL, into: manager)
        #expect(ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))
        #expect(try manager.messageCount() == 1)
        #expect(try manager.sessionCount() == 1)
    }

    @Test("replace переносит чеклист, снимки, индекс файлов и кодграф (2026-12-14)")
    func replaceKeepsSideTables() throws {
        let env = try makeEnv(name: "side")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)
        let prefix = manager.tablePrefix
        let todos = "\(prefix)_todos"
        try ProjectSideTableSchema.createAll(db: manager.db, tablePrefix: prefix)
        try manager.db.run("INSERT INTO \(todos) (position, item_json) VALUES (0, '{}')")

        let backupURL = env.base.appendingPathComponent("backup.db")
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)
        try ProjectNamespaceTransfer.replace(from: backupURL, into: manager)

        for table in [todos, "\(prefix)_snapshots", "\(prefix)_file_index",
                      "\(prefix)_file_index_meta", "\(prefix)_code_files",
                      "\(prefix)_code_symbols", "\(prefix)_code_edges"] {
            let exists = (try? manager.db.scalar(
                "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ?", table)) as? Int64
            #expect(exists == 1, "после восстановления нет таблицы \(table)")
        }
        let rows = (try? manager.db.scalar("SELECT count(*) FROM \(todos)")) as? Int64
        #expect(rows == 1, "строка чеклиста из бэкапа не восстановлена")
    }

    @Test("после dropNamespace кэш DDL сброшен: запись в чеклист снова работает")
    func dropResetsSideSchemaCache() throws {
        let env = try makeEnv(name: "dropcache")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)
        let todos = "\(manager.tablePrefix)_todos"
        let snapshots = "\(manager.tablePrefix)_snapshots"
        try ProjectTodoStore.ensureSchema(db: manager.db, table: todos)
        try ProjectSnapshotManager.ensureSchema(db: manager.db, table: snapshots)

        try ProjectNamespaceTransfer.dropNamespace(manager)

        // Раньше ключ кэша оставался, DDL не выполнялся и INSERT падал.
        try ProjectTodoStore.ensureSchema(db: manager.db, table: todos)
        try ProjectSnapshotManager.ensureSchema(db: manager.db, table: snapshots)
        try manager.db.run("INSERT INTO \(todos) (position, item_json) VALUES (0, '{}')")
        let rows = (try? manager.db.scalar("SELECT count(*) FROM \(todos)")) as? Int64
        #expect(rows == 1)
    }

    @Test("dropNamespace удаляет все таблицы проекта")
    func dropRemovesEverything() throws {
        let env = try makeEnv(name: "drop")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)
        #expect(ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))

        try ProjectNamespaceTransfer.dropNamespace(manager)
        #expect(!ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))
        // После физического удаления таблиц методы чтения недоступны —
        // данные проекта действительно очищены (проверено выше).
    }

    @Test("estimatedSizeBytes отражает наличие данных")
    func sizeEstimatesDataPresence() throws {
        let env = try makeEnv(name: "size")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try ProjectDatabaseManager.manager(
            forProjectPath: env.projectPath,
            homeDirectory: env.home
        )
        let before = try ProjectNamespaceTransfer.estimatedSizeBytes(manager)

        try manager.insertSession(id: "s1", title: "T", directory: env.projectPath)
        let after = try ProjectNamespaceTransfer.estimatedSizeBytes(manager)

        // Устойчиво к dbstat (пустые таблицы могут занимать страницы):
        // после добавления данных размер не меньше, чем до.
        #expect(after >= before)
        #expect(after > 0)
    }
}

@Suite("NamespaceTransfer SQL hardening — LIKE escape и quoted identifiers")
struct ProjectNamespaceTransferHardeningTests {

    @Test("likePattern экранирует % и _ префикса, суффикс остаётся wildcard'ом")
    func likePatternEscapesWildcards() {
        #expect(ProjectNamespaceTransfer.likePattern(forPrefix: "ns_ab") == "ns\\_ab\\_%")
        #expect(ProjectNamespaceTransfer.likePattern(forPrefix: "a%b\\c") == "a\\%b\\\\c\\_%")
        #expect(ProjectNamespaceTransfer.likePattern(forPrefix: "plain") == "plain\\_%")
    }

    @Test("quotedIdentifier оборачивает и удваивает внутренние кавычки")
    func quotedIdentifierQuotes() {
        #expect(ProjectNamespaceTransfer.quotedIdentifier("messages") == "\"messages\"")
        #expect(ProjectNamespaceTransfer.quotedIdentifier("we\"ird") == "\"we\"\"ird\"")
    }
}

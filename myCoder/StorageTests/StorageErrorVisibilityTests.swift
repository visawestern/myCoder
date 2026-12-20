import Testing
import Foundation
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport
import MyCoderStorageTestSupport

/// Книга улучшений, п. 5.1, «как сломать»: запись в БД, которая не может
/// писать (только чтение) или занята другим соединением, больше не исчезает
/// молча — строка с контекстом и причиной попадает в лог. Строки ловятся
/// task-local `AppLog.failureSink`; реального ожидания нет (busy timeout 0).
@Suite("Ошибки хранилища видны в логе (книга, п. 5.1)", .timeLimit(.minutes(1)))
struct StorageErrorVisibilityTests {

    @Test("БД только для чтения: ожидаемая задача не записана, ошибка в логе")
    func readOnlyWriteIsLogged() throws {
        let db = DatabaseManager(inMemory: true)
        try db.insertProject(id: "p1", name: "P", path: "/tmp/p1")
        try db.insertSession(id: "s1", projectId: "p1", title: "Chat", directory: "/tmp/p1")
        let connection = try #require(db.db)
        try connection.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db)
        let task = ExpectedTask(sessionID: "s1", text: "Исправь парсер")

        let lines = SendableBox<[String]>([])
        AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            bridge.insertExpectedTask(task)
        }

        #expect(lines.value.count == 1)
        let line = try #require(lines.value.first)
        #expect(line.contains("Insert expected task \(task.id)"))
        #expect(line.contains("readonly"))
        try connection.execute("PRAGMA query_only = OFF")
        #expect(try db.expectedTasks(sessionId: "s1").isEmpty)
    }

    @Test("Нет подключения: ожидаемая задача не пропадает без записи об ошибке")
    func unavailableDatabaseWriteIsLogged() {
        let db = DatabaseManager(inMemory: true)
        db.db = nil
        let bridge = DatabaseBridge(db: db)
        let task = ExpectedTask(sessionID: "s1", text: "Новая задача")
        let lines = SendableBox<[String]>([])

        AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            bridge.insertExpectedTask(task)
        }

        #expect(lines.value == [
            AppLog.failureLine(context: "Insert expected task \(task.id)", error: DatabaseError.notInitialized),
        ])
    }

    @Test("Файл БД занят другим соединением: очистка чеклиста видна в логе, данные целы")
    func busyFileIsLoggedAndDataSurvives() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("busy-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("busy.db").path

        let manager = DatabaseManager(inMemory: true)
        let connection = try Connection(path)
        connection.busyTimeout = 0 // занято → ошибка сразу, без ожидания
        manager.db = connection
        let project = dir.appendingPathComponent("project").path
        try ProjectTodoStore.saveItems([["content": "keep me"]], projectPath: project,
                                       sessionID: nil, isProjectless: false, database: manager)

        let locker = try Connection(path)
        try locker.execute("BEGIN EXCLUSIVE")
        let lines = SendableBox<[String]>([])
        AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            ProjectTodoStore.clear(projectPath: project, sessionID: nil, isProjectless: false, database: manager)
        }
        try locker.execute("ROLLBACK")

        #expect(lines.value.count == 1)
        let line = try #require(lines.value.first)
        #expect(line.contains("Clear checklist"))
        #expect(line.contains("locked"))
        let items = ProjectTodoStore.loadItems(projectPath: project, sessionID: nil,
                                               isProjectless: false, database: manager)
        #expect(items.count == 1)
    }

    @Test("Битые шаги плана в базе: пустой список, как раньше, но причина в логе")
    func corruptStoredStepsAreLogged() {
        let lines = SendableBox<[String]>([])
        let steps = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            SessionStepsPersistenceLogic.decode("not json")
        }
        #expect(steps.isEmpty)
        #expect(lines.value.count == 1)
        #expect(lines.value.first?.contains("Decode stored plan steps") == true)
    }

    @Test("Очищенный черновик мастера (пустая строка) — не ошибка, лог пуст")
    func clearedSpecDraftIsNotAnError() throws {
        let home = try TestDatabaseScratch.directory("spec-draft-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let project = home.appendingPathComponent("project-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { ProjectDatabaseManager.evictProject(projectPath: project.path) }
        let bridge = DatabaseBridge(db: DatabaseManager(inMemory: true), projectHomeDirectory: home)
        #expect(bridge.clearSpecWizardDraft(projectPath: project.path))

        let lines = SendableBox<[String]>([])
        let draft = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            bridge.loadSpecWizardDraft(projectPath: project.path)
        }
        #expect(draft == nil)
        #expect(lines.value.isEmpty)
    }
}

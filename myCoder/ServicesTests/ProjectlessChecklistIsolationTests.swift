import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Owner report 2026-12-03: `todo_read` без аргументов в ПУСТОМ чате
/// вернуло чеклист другой сессии («Рыбы/Трава/Камни…» + uuid-id задачи).
///
/// Корень: чат без проекта работает в HOME (`toolWorkingDirectory` = home), а
/// `todos.json` клался по пути проекта → `~/.mycoder/todos.json`. Все чаты
/// группы «Chats» делили ОДИН файл, поэтому новый пустой чат видел чужой
/// чеклист. Чеклист чата без проекта теперь живёт по id сессии.
@MainActor
@Suite("Чеклист чата без проекта изолирован по сессии")
struct ProjectlessChecklistIsolationTests {

    private func home() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func executor(home: URL, sessionId: String?) -> ProjectWebToolExecutor {
        ProjectWebToolExecutor(
            projectRoot: home.path,
            fileManager: .default,
            sessionId: sessionId,
            accessLevel: .fullAccess,
            isProjectless: true,
            homeDirectory: home
        )
    }

    @Test("Чеклист двух чатов без проекта не пересекается")
    func projectlessSessionsAreIsolated() async throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        // Уникальные id: таблицы живут в общем DatabaseManager.shared —
        // фиксированные "chat-a/chat-b" пересекались между прогонами
        // и параллельными процессами (остатки строк в настоящей БД).
        let a = executor(home: home, sessionId: "chat-a-\(UUID().uuidString)")
        let b = executor(home: home, sessionId: "chat-b-\(UUID().uuidString)")

        let write = await a.execute(WebToolCall(name: "todo_write",
            arguments: ["todos": #"[{"id":"1","content":"Рыбы","status":"in_progress"}]"#]))
        #expect(write.hasPrefix("ok"), "write failed: \(write)")

        let readA = await a.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(readA.contains("Рыбы"), "своя сессия видит свой чеклист")

        let readB = await b.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(!readB.contains("Рыбы"),
                "пустая сессия не должна наследовать чужой чеклист; got: \(readB)")
    }

    @Test("Чеклист чата без проекта изолирован таблицей по id сессии")
    func projectlessFileKeyedBySession() throws {
        let home = try home()
        let executor = self.executor(home: home, sessionId: "ses-42")
        let expected = ProjectTodoStore.tableName(
            projectPath: home.path, sessionID: "ses-42", isProjectless: true)
        #expect(executor.todoTableName() == expected)
        let other = self.executor(home: home, sessionId: "ses-43")
        #expect(other.todoTableName() != expected)
    }

    @Test("Удаление чата без проекта удаляет таблицу его чеклиста")
    func dropSessionTableRemovesChecklist() throws {
        let database = DatabaseManager.createInMemory()
        let sessionID = "drop-\(UUID().uuidString)"
        try ProjectTodoStore.saveItems([["id": "1", "content": "Рыбы", "status": "pending"]],
                                       projectPath: "", sessionID: sessionID,
                                       isProjectless: true, database: database)
        let table = ProjectTodoStore.tableName(projectPath: "", sessionID: sessionID,
                                               isProjectless: true)
        let exists = "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='\(table)'"
        #expect((try? database.db?.scalar(exists)) as? Int64 == 1)

        ProjectTodoStore.dropSessionTable(sessionID: sessionID, database: database)
        #expect((try? database.db?.scalar(exists)) as? Int64 == 0)
        // После удаления таблица создаётся заново при следующей записи.
        #expect(ProjectTodoStore.loadItems(projectPath: "", sessionID: sessionID,
                                           isProjectless: true, database: database).isEmpty)
    }

    @Test("Чат с проектом по-прежнему делит чеклист внутри проекта (регрессия)")
    func projectChatKeepsProjectChecklist() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("proj-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let a = ProjectWebToolExecutor(projectRoot: root.path, sessionId: "s1",
                                      accessLevel: .fullAccess, isProjectless: false)
        let b = ProjectWebToolExecutor(projectRoot: root.path, sessionId: "s2",
                                      accessLevel: .fullAccess, isProjectless: false)
        let write = await a.execute(WebToolCall(name: "todo_write",
            arguments: ["todos": #"[{"id":"1","content":"Общий","status":"pending"}]"#]))
        #expect(write.hasPrefix("ok"))
        // Обе сессии одного проекта видят один чеклист (namespace проекта).
        #expect(a.todoTableName() == b.todoTableName())
        #expect((await b.execute(WebToolCall(name: "todo_read", arguments: [:]))).contains("Общий"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".mycoder").path),
                "чеклист не должен создавать .mycoder в проекте")
    }

    @Test("task_create/task_update в чате без проекта тоже изолированы по сессии")
    func granularToolsAreSessionScoped() async throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let a = executor(home: home, sessionId: "chat-a")
        let b = executor(home: home, sessionId: "chat-b")
        let created = await a.execute(WebToolCall(name: "task_create",
            arguments: ["content": "шаг A", "status": "pending"]))
        #expect(created.hasPrefix("ok: created task"))
        let readB = await b.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(!readB.contains("шаг A"), "task_create другой сессии не течёт; got: \(readB)")
    }
}
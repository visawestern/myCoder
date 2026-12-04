import Foundation
import Testing
@testable import myCoder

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
        let a = executor(home: home, sessionId: "chat-a")
        let b = executor(home: home, sessionId: "chat-b")

        let write = await a.execute(WebToolCall(name: "todo_write",
            arguments: ["todos": #"[{"id":"1","content":"Рыбы","status":"in_progress"}]"#]))
        #expect(write.hasPrefix("ok"), "write failed: \(write)")

        let readA = await a.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(readA.contains("Рыбы"), "своя сессия видит свой чеклист")

        let readB = await b.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(!readB.contains("Рыбы"),
                "пустая сессия не должна наследовать чужой чеклист; got: \(readB)")
    }

    @Test("Файл чеклиста чата без проекта лежит по id сессии, а не в домне корня")
    func projectlessFileKeyedBySession() throws {
        let home = try home()
        let executor = self.executor(home: home, sessionId: "ses-42")
        let url = executor.todoFileURL()
        #expect(url.lastPathComponent == "todos.json")
        #expect(url.path.contains("/ses-42/"), "чеклист должен лежать в каталоге сессии: \(url.path)")
        #expect(url.path.hasPrefix(home.path), "внутри домашнего каталога: \(url.path)")
        // Пустой/неизвестный sessionId не должен писать в общий корневой файл.
        let noSession = self.executor(home: home, sessionId: nil)
        #expect(noSession.todoFileURL().path.contains("/sessions/") == false)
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
        // Обе сессии одного проекта видят один чеклист — и путь именно проектный.
        #expect(a.todoFileURL().path.hasPrefix(root.path))
        #expect((await b.execute(WebToolCall(name: "todo_read", arguments: [:]))).contains("Общий"))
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
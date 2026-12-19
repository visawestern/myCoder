import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderServicesLogging

@Suite("План закрывается только собственной подтверждённой работой")
struct PlanWorkEvidenceTests {
    private func executor() throws -> ProjectWebToolExecutor {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return ProjectWebToolExecutor(projectRoot: root.path, sessionId: UUID().uuidString, accessLevel: .fullAccess)
    }

    @Test("Не засчитываются старый вызов, чтение вместо правки, посторонняя запись и ошибка записи")
    func successfulRelatedActionOnly() async throws {
        let exec = try executor()
        defer { try? FileManager.default.removeItem(atPath: exec.projectRoot) }
        let write = WebToolCall(name: "write_file", arguments: ["path": "Auth.swift", "content": "struct Auth {}"])
        let first = #"{"id":"a","content":"Fix Auth.swift","status":"completed"}"#
        let second = #"{"id":"b","content":"Fix Billing.swift","status":"completed"}"#
        let close = WebToolCall(name: "todo_write", arguments: ["todos": "[\(first),\(second)]"])
        _ = await exec.execute(write)
        let stale = await exec.execute(close)
        #expect(stale.contains("NOT completed without evidence"))
        _ = await exec.execute(WebToolCall(name: "read_file", arguments: ["path": "Auth.swift"]))
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: ["path": "elsewhere", "content": "other"]))
        _ = await exec.execute(WebToolCall(name: "edit_file", arguments: [
            "path": "Auth.swift", "old": "does not exist", "new": "bad"
        ]))
        _ = await exec.execute(close)
        #expect(exec.loadTodoItems().compactMap { $0["status"] as? String } == ["in_progress", "in_progress"])
        _ = await exec.execute(write)
        let partial = await exec.execute(close)
        #expect(partial.contains("Billing.swift"))
        #expect(exec.loadTodoItems().compactMap { $0["status"] as? String } == ["completed", "in_progress"])
        let session = try #require(exec.sessionId)
        let lines = await GenerationLogStore.shared.entries(sessionID: session).map(\.text)
        #expect(lines.contains { $0.contains("todo a") && $0.contains("write_file") })
        #expect(lines.contains { $0.contains("NOT completed") })
    }

    @Test("Каждое принятое completed оставляет в консоли строку с подтвердившими инструментами")
    func acceptedCompletionIsLogged() async throws {
        let exec = try executor()
        defer { try? FileManager.default.removeItem(atPath: exec.projectRoot) }
        let session = try #require(exec.sessionId)
        let open = #"[{"id":"a","content":"Fix Auth.swift","status":"in_progress"},"#
            + #"{"id":"b","content":"Fix Billing.swift","status":"in_progress"}]"#
        _ = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": open]))
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: [
            "path": "Auth.swift", "content": "struct Auth {}"
        ]))
        let close = #"[{"id":"a","content":"Fix Auth.swift","status":"completed"},"#
            + #"{"id":"b","content":"Fix Billing.swift","status":"in_progress"}]"#
        let todo = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": close]))
        let note = #"completed with evidence: todo a "Fix Auth.swift" (write_file)"#
        #expect(todo.contains(note))
        #expect(!todo.contains("todo b"))
        // task_update через execute: та же строка и в ответе, и в консоли.
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: [
            "path": "Billing.swift", "content": "struct Billing {}"
        ]))
        let update = await exec.execute(WebToolCall(name: "task_update", arguments: ["id": "b", "status": "completed"]))
        #expect(update.hasPrefix("ok: updated task b [completed]"))
        #expect(update.contains(#"completed with evidence: todo b "Fix Billing.swift" (write_file)"#))
        let lines = await GenerationLogStore.shared.entries(sessionID: session).map(\.text)
        #expect(lines.contains { $0.contains(note) })
        #expect(lines.contains { $0.contains("completed with evidence: todo b") })
        // Повтор того же completed не пишет новую строку: пункт уже закрыт.
        let again = await exec.execute(WebToolCall(name: "task_update", arguments: ["id": "a", "status": "completed"]))
        #expect(!again.contains("completed with evidence"))
    }

    @Test("Одна операция не закрывает два дела, повторное открытие требует новой работы")
    func cannotReuseEvidence() async throws {
        let exec = try executor()
        defer { try? FileManager.default.removeItem(atPath: exec.projectRoot) }
        let first = exec.taskCreate(content: "Fix Auth.swift", status: "in_progress")
        let second = exec.taskCreate(content: "Fix Billing.swift", status: "in_progress")
        let a = String(first.split(separator: " ")[3])
        let b = String(second.split(separator: " ")[3])
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: ["path": "Auth.swift", "content": "ok"]))
        #expect(exec.taskUpdate(id: b, content: nil, status: "completed").contains("no evidence"))
        #expect(exec.taskUpdate(id: a, content: nil, status: "completed").contains("[completed]"))
        _ = exec.taskUpdate(id: a, content: nil, status: "in_progress")
        #expect(exec.taskUpdate(id: a, content: nil, status: "completed").contains("no evidence"))
    }

    @Test("Запрос скриншота сам по себе не доказывает браузерную проверку")
    func missingScreenshot() async throws {
        let exec = try executor()
        defer { try? FileManager.default.removeItem(atPath: exec.projectRoot) }
        let created = exec.taskCreate(content: "Browser verification", status: "in_progress")
        let id = String(created.split(separator: " ")[3])
        let result = await exec.execute(WebToolCall(name: "browser_fetch", arguments: [
            "url": "https://example.invalid", "screenshot": "true"
        ]))
        #expect(result.contains("bridge not available"))
        #expect(exec.taskUpdate(id: id, content: nil, status: "completed").contains("no evidence"))
    }

    @Test("Недопустимые id и смена формулировки не открывают обход")
    func preventsIdentityReuse() async throws {
        let exec = try executor()
        defer { try? FileManager.default.removeItem(atPath: exec.projectRoot) }
        let item = #"{"id":"1","content":"Write a.txt","status":"in_progress"}"#
        #expect(exec.todoWrite(todosJson: "[\(item),\(item)]").hasPrefix("error:"))
        _ = exec.todoWrite(todosJson: "[\(item)]")
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"]))
        #expect(exec.taskUpdate(id: "1", content: "Write b.txt", status: "completed").contains("no evidence"))
    }

    @Test("Одновременные добавления задач не затирают друг друга")
    func concurrentTasks() async throws {
        let exec = try executor()
        defer { try? FileManager.default.removeItem(atPath: exec.projectRoot) }
        await withTaskGroup(of: String.self) { group in
            for index in 0..<10 {
                group.addTask { exec.taskCreate(content: "Write \(index).txt", status: "in_progress") }
            }
            for await result in group { #expect(result.hasPrefix("ok:")) }
        }
        #expect(exec.loadTodoItems().count == 10)
    }
}

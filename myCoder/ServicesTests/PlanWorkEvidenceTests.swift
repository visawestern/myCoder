import Foundation
import Testing
import MyCoderStorageTestSupport
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderServicesLogging

@Suite("План закрывается только собственной подтверждённой работой")
struct PlanWorkEvidenceTests {
    @Test func unchangedWritesDoNotAdvanceThePlan() async throws {
        let tool = try executor()
        defer { cleanup(tool) }
        let plan = #"[{"id":"1","content":"Save","status":"pending"}]"#
        #expect(tool.todoWrite(todosJson: plan).hasPrefix("ok"))
        #expect(tool.todoWrite(todosJson: plan).contains("changed nothing"))
        let write = WebToolCall(name: "write_file", arguments: ["path": "result.txt", "content": "abc"])
        let first = await tool.execute(write)
        #expect(first.hasPrefix("ok:"))
        let repeated = await tool.execute(write)
        #expect(repeated.contains("changed nothing"))
        let url = URL(fileURLWithPath: tool.projectRoot).appendingPathComponent("result.txt")
        try Data([255, 254, 255]).write(to: url)
        let append = WebToolCall(name: "append_file", arguments: ["path": "result.txt", "content": "x"])
        let refused = await tool.execute(append)
        #expect(refused.hasPrefix("error:"))
        #expect(try Data(contentsOf: url) == Data([255, 254, 255]))
        try FileManager.default.removeItem(at: url)
        let created = await tool.execute(append)
        #expect(created.hasPrefix("ok:"))
        #expect(try Data(contentsOf: url) == Data("x".utf8))
    }

    @Test func unchangedTaskIsAnError() throws {
        let tool = try executor()
        defer { cleanup(tool) }
        _ = tool.todoWrite(todosJson: #"[{"id":"2","content":"Check UI","status":"pending"}]"#)
        #expect(tool.taskUpdate(id: "2", content: nil, status: "in_progress").hasPrefix("ok:"))
        #expect(tool.taskUpdate(id: "2", content: "Check UI", status: "in_progress").hasPrefix("error:"))
        #expect(tool.taskUpdate(id: "2", content: "Check UX", status: "in_progress").hasPrefix("ok:"))
    }

    /// - Input: optional independent in-memory console.
    /// - Output: one executor with exclusively owned project and explicit LSP home.
    /// - What: use only runner-pinned fixture scratch; no ambient HOME or profile.
    /// - Dependencies: TestDatabaseScratch and ToolRuntimeServices.
    private func executor(console: ChatConsole? = nil) throws -> ProjectWebToolExecutor {
        let root = try TestDatabaseScratch.directory("plan-evidence")
        return ProjectWebToolExecutor(projectRoot: root.path, sessionId: UUID().uuidString, accessLevel: .fullAccess,
            homeDirectory: root, console: console,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
    }

    /// - Input: exact executor created by the owned fixture above.
    /// - Output: none; removes only its still-owned project directory.
    /// - What: retire the specific fixture without an ambient path cleanup.
    /// - Dependencies: TestDatabaseScratch cleanup checks.
    private func cleanup(_ executor: ProjectWebToolExecutor) {
        TestDatabaseScratch.cleanup(URL(fileURLWithPath: executor.projectRoot, isDirectory: true))
    }

    @Test("Повторное открытие в соседнем чате отменяет старое доказательство только этого пункта")
    func reopenedInAnotherChat() async throws {
        let first = try executor()
        defer { cleanup(first) }
        // Соседний чат того же приложения делит журнал доказательств (п. 3.4).
        let second = ProjectWebToolExecutor(projectRoot: first.projectRoot, sessionId: UUID().uuidString,
            accessLevel: .fullAccess, homeDirectory: URL(fileURLWithPath: first.projectRoot, isDirectory: true),
            services: first.services)
        let both = #"[{"id":"a","content":"Write Auth.swift","status":"in_progress"},{"id":"b","content":"Write Billing.swift","status":"in_progress"}]"#
        _ = first.todoWrite(todosJson: both)
        for file in ["Auth.swift", "Billing.swift"] {
            let result = await first.execute(WebToolCall(name: "write_file", arguments: ["path": file, "content": "old"]))
            #expect(result.hasPrefix("ok:"))
        }
        #expect(second.taskUpdate(id: "a", content: nil, status: "pending").hasPrefix("ok:"))
        #expect(second.taskUpdate(id: "a", content: nil, status: "in_progress").hasPrefix("ok:"))
        let denied = first.taskUpdate(id: "a", content: nil, status: "completed")
        #expect(denied.contains("no evidence of work"))
        let kept = first.taskUpdate(id: "b", content: nil, status: "completed")
        #expect(kept.contains("completed with evidence: todo b"))
        _ = await first.execute(WebToolCall(name: "write_file", arguments: ["path": "Auth.swift", "content": "new"]))
        let accepted = first.taskUpdate(id: "a", content: nil, status: "completed")
        #expect(accepted.contains("completed with evidence: todo a"))
    }

    @Test("Не засчитываются старый вызов, чтение вместо правки, посторонняя запись и ошибка записи")
    func successfulRelatedActionOnly() async throws {
        // Своя консоль теста (книга, п. 3.4): общей консоли больше нет.
        let store = await GenerationLogStore()
        let exec = try executor(console: ChatConsole(store: store))
        defer { cleanup(exec) }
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
        let unchanged = await exec.execute(write)
        #expect(unchanged.contains("changed nothing"))
        _ = await exec.execute(close)
        #expect(exec.loadTodoItems().compactMap { $0["status"] as? String } == ["in_progress", "in_progress"])
        let changed = await exec.execute(WebToolCall(name: "write_file", arguments: [
            "path": "Auth.swift", "content": "struct Auth { let enabled: Bool }"
        ]))
        #expect(changed.hasPrefix("ok: wrote"))
        let partial = await exec.execute(close)
        #expect(partial.contains("Billing.swift"))
        #expect(exec.loadTodoItems().compactMap { $0["status"] as? String } == ["completed", "in_progress"])
        let session = try #require(exec.sessionId)
        let lines = await store.entries(sessionID: session).map(\.text)
        #expect(lines.contains { $0.contains("todo a") && $0.contains("write_file") })
        #expect(lines.contains { $0.contains("NOT completed") })
        #expect(lines.filter { $0.contains("completed with evidence: todo a") }.count == 1)
        #expect(!lines.contains { $0.contains("completed with evidence: todo b") })
    }

    @Test("Каждое принятое completed оставляет в консоли строку с подтвердившими инструментами")
    func acceptedCompletionIsLogged() async throws {
        // Своя консоль теста (книга, п. 3.4): общей консоли больше нет.
        let store = await GenerationLogStore()
        let exec = try executor(console: ChatConsole(store: store))
        defer { cleanup(exec) }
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
        let lines = await store.entries(sessionID: session).map(\.text)
        #expect(lines.contains { $0.contains(note) })
        #expect(lines.contains { $0.contains("completed with evidence: todo b") })
        // Повтор того же completed не пишет новую строку: пункт уже закрыт.
        let again = await exec.execute(WebToolCall(name: "task_update", arguments: ["id": "a", "status": "completed"]))
        #expect(!again.contains("completed with evidence"))
    }

    @Test("Одна операция не закрывает два дела, повторное открытие требует новой работы")
    func cannotReuseEvidence() async throws {
        let exec = try executor()
        defer { cleanup(exec) }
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
        defer { cleanup(exec) }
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
        defer { cleanup(exec) }
        let item = #"{"id":"1","content":"Write a.txt","status":"in_progress"}"#
        #expect(exec.todoWrite(todosJson: "[\(item),\(item)]").hasPrefix("error:"))
        _ = exec.todoWrite(todosJson: "[\(item)]")
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"]))
        #expect(exec.taskUpdate(id: "1", content: "Write b.txt", status: "completed").contains("no evidence"))
    }

    @Test("Одновременные добавления задач не затирают друг друга")
    func concurrentTasks() async throws {
        let exec = try executor()
        defer { cleanup(exec) }
        await withTaskGroup(of: String.self) { group in
            for index in 0..<10 {
                group.addTask { exec.taskCreate(content: "Write \(index).txt", status: "in_progress") }
            }
            for await result in group { #expect(result.hasPrefix("ok:")) }
        }
        #expect(exec.loadTodoItems().count == 10)
    }

    @Test("Два todo_write с одним снимком сохраняют независимые изменения и добавления")
    func concurrentReplacements() async throws {
        let exec = try executor()
        defer { cleanup(exec) }
        let a = #"{"id":"a","content":"Write a.txt","status":"pending"}"#
        let b = #"{"id":"b","content":"Write b.txt","status":"pending"}"#
        let activeA = a.replacingOccurrences(of: "pending", with: "in_progress")
        let activeB = b.replacingOccurrences(of: "pending", with: "in_progress")
        let c = #"{"id":"c","content":"Write c.txt","status":"pending"}"#
        let d = #"{"id":"d","content":"Write d.txt","status":"pending"}"#
        _ = exec.todoWrite(todosJson: "[\(a),\(b)]")
        // Оба вызова уже прочитали список. Порядок захвата блокировки произвольный.
        let baseline = exec.loadTodoItems().map(ProjectWebToolExecutor.evidenceItem(from:))
        await withTaskGroup(of: String.self) { group in
            for json in ["[\(activeA),\(b),\(c)]", "[\(a),\(activeB),\(d)]"] {
                group.addTask { exec.todoWrite(todosJson: json, baseline: baseline) }
            }
            for await result in group { #expect(result.hasPrefix("ok:")) }
        }
        let rows = exec.loadTodoItems().map(ProjectWebToolExecutor.evidenceItem(from:))
        #expect(Set(rows.map(\.id)) == ["a", "b", "c", "d"])
        #expect(Set(rows.filter { $0.status == "in_progress" }.map(\.id)) == ["a", "b"])
        let conflict = a.replacingOccurrences(of: "a.txt", with: "other.txt")
        #expect(exec.todoWrite(todosJson: "[\(conflict),\(b)]", baseline: baseline).contains("concurrent changes"))
        #expect(exec.loadTodoItems().map(ProjectWebToolExecutor.evidenceItem(from:)) == rows)
    }

    @Test("Только читаемый снимок browser_fetch подтверждает проверку, текст страницы и битый кадр не подходят")
    func capturedScreenshot() async throws {
        // Своя консоль теста (книга, п. 3.4): общей консоли больше нет.
        let store = await GenerationLogStore()
        var exec = try executor(console: ChatConsole(store: store))
        defer { cleanup(exec) }
        let item = #"{"id":"web","content":"Browser verification","status":"in_progress"}"#
        _ = exec.todoWrite(todosJson: "[\(item)]")
        let close = WebToolCall(name: "task_update", arguments: ["id": "web", "status": "completed"])
        let fetch = WebToolCall(name: "browser_fetch", arguments: ["url": "http://127.0.0.1/", "screenshot": "true"])
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAC0lEQVR4nGNgwAQAABQAAX3+Hu4AAAAASUVORK5CYII="))
        exec.bridge = PageCapture(data: png)
        _ = await exec.execute(WebToolCall(name: "browser_fetch", arguments: ["url": "http://127.0.0.1/"]))
        let textOnly = await exec.execute(close)
        #expect(textOnly.contains("no evidence"))
        exec.bridge = PageCapture(data: Data("not an image".utf8))
        _ = await exec.execute(fetch)
        let corrupt = await exec.execute(close)
        #expect(corrupt.contains("no evidence"))
        exec.bridge = PageCapture(data: png)
        _ = await exec.execute(fetch)
        let accepted = await exec.execute(close)
        #expect(accepted.contains("completed with evidence: todo web"))
        #expect(accepted.contains("(browser_fetch)"))
        #expect(exec.loadTodoItems().first?["status"] as? String == "completed")
        let session = try #require(exec.sessionId)
        let lines = await store.entries(sessionID: session).map(\.text)
        #expect(lines.filter { $0.contains("todo web · browser_fetch · ok") }.count == 1)
        #expect(lines.filter { $0.contains("completed with evidence: todo web") }.count == 1)
    }

    private struct PageCapture: BrowserAutomationBridge {
        let data: Data
        func evaluateJS(_ script: String) async throws -> Any? { nil }
        func readText(selector: String) async throws -> String { "sample" }
        func exists(selector: String) async throws -> Bool { true }
        func click(selector: String) async throws {}
        func navigate(to url: String) async throws {}
        func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
        func pageText() async throws -> String { "sample" }
        func currentURL() async throws -> String { "http://127.0.0.1/" }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func screenshot(selector: String?) async throws -> Data { data }
        func wait(ms: Int) async {}
    }
}

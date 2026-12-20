import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// `todo_write`: наш формат под формат модели. Модель передаёт `todos` как
/// настоящий JSON-массив `{id, content, status}`. Корневая причина постоянных
/// ошибок была: myCoder стрингифицировал нескаляр `"\(v)"` в OpenStep plist
/// `(...)`/`{ k = v; }`, а `todo_write` ждал JSON. + статус нормализуется,
/// синтаксис ошибки и системный промпт показывают корректный JSON.
@MainActor
@Suite("todo_write — формат модели, JSON, статус, ошибка")
struct TodoWriteModelFormatTests {

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("todo-fmt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: jsonScalarString

    @Test("jsonScalarString: нескаляр (массив/объект) → JSON, не plist")
    func nonScalarBecomesJSON() throws {
        let todos: JSONValue = [
            ["id": "1", "content": "сделать X", "status": "pending"],
            ["id": "2", "content": "проверить", "status": "in_progress"]
        ]
        let s = WebToolProtocolEmulator.jsonScalarString(todos)
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [[String: Any]])
        #expect(parsed.count == 2)
        #expect(parsed.first?["id"] as? String == "1")
        #expect(parsed.first?["status"] as? String == "pending")
        // НЕ OpenStep plist:
        #expect(!s.hasPrefix("("))
        #expect(!s.contains(" = "))
        #expect(!s.contains(";"))
    }

    @Test("jsonScalarString: объект → JSON-объект; скаляры без изменений")
    func dictBecomesJSONAndScalarsUnchanged() throws {
        let d = WebToolProtocolEmulator.jsonScalarString(["a": 1, "b": "x"])
        #expect((try JSONSerialization.jsonObject(with: Data(d.utf8)) as? [String: Any])?["b"] as? String == "x")
        #expect(WebToolProtocolEmulator.jsonScalarString("hello") == "hello")
        #expect(WebToolProtocolEmulator.jsonScalarString(42) == "42")
        #expect(WebToolProtocolEmulator.jsonScalarString(true) == "true")
    }

    // MARK: todoWrite

    @Test("todo_write: модель передаёт todos как JSON-массив — успех")
    func modelStyleTodosSucceed() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        // То, что myCoder кладёт в call.arguments["todos"] после jsonScalarString:
        let todos = """
        [{"content":"Проследить цепочку рекомендаций главной","id":"inspect-frontend","status":"in_progress"},
         {"content":"Проверить backend-контракт","id":"inspect-backend","status":"pending"}]
        """
        let result = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": todos]))
        #expect(result.hasPrefix("ok"), "got \(result)")
        let read = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(read.contains("Проследить цепочку"))
        #expect(read.contains("inspect-frontend"))
    }

    @Test("todo_write: end-to-end parseSingleCall → execute (модель валидный JSON)")
    func endToEndParseSingleCall() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        let raw = #"{"name":"todo_write","args":{"todos":[{"id":"1","content":"a","status":"in_progress"},{"id":"2","content":"b","status":"pending"}]}}"#
        let call = try #require(WebToolProtocolEmulator.parseSingleCall(raw))
        #expect(call.name == "todo_write")
        let todos = try #require(try JSONSerialization.jsonObject(with: Data((call.arguments["todos"] ?? "").utf8)) as? [[String: Any]])
        #expect(todos.count == 2, "todos остаётся JSON-массивом, got \(call.arguments["todos"] ?? "")")
        let result = await exec.execute(call)
        #expect(result.hasPrefix("ok"), "got \(result)")
    }

    @Test("todo_write: статус нормализуется; неизвестный → pending; content/id обязательны")
    func statusNormalizedAndFieldsRequired() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        let todos = """
        [{"id":"1","content":"a","status":"in-progress"},
         {"id":"2","content":"Write proof.txt","status":"done"},
         {"id":"3","content":"c"},
         {"id":"4","content":"d","status":"weird"}]
        """
        let close = WebToolCall(name: "todo_write", arguments: ["todos": todos])
        let result = await exec.execute(close)
        #expect(result.hasPrefix("ok"), "got \(result)")
        #expect(result.contains("NOT completed without evidence"))
        #expect(exec.loadTodoItems().compactMap { $0["status"] as? String } == ["in_progress", "in_progress", "pending", "pending"])
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: ["path": "proof.txt", "content": "proof"]))
        let accepted = await exec.execute(close)
        #expect(accepted.contains("completed with evidence: todo 2"))
        #expect(exec.loadTodoItems().compactMap { $0["status"] as? String } == ["in_progress", "completed", "pending", "pending"])
        // id пустой → честная ошибка с корректным примером
        let bad = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": #"[{"content":"x"}]"#]))
        #expect(bad.contains("error") && bad.contains("non-empty 'id'"))
        #expect(bad.contains("\"id\"") && bad.contains("\"content\""))
    }

    // MARK: error syntax + system prompt

    @Test("ошибка невалидного JSON показывает корректный JSON-синтаксис")
    func invalidJSONErrorShowsCorrectSyntax() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        let result = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": "not valid json"]))
        #expect(result.contains("пример"))
        #expect(result.contains("\"id\"") && result.contains("\"content\"") && result.contains("\"status\""))
        // корректный JSON-пример, не plist:
        #expect(!result.contains(" = ") && !result.hasSuffix("("))
    }

    @Test("системный промпт todo_write требует настоящий JSON-массив и корректный status")
    func systemPromptCorrect() {
        let guide = ToolInstructionGuide.build()
        #expect(guide.contains("todo_write"))
        #expect(guide.contains("JSON array"))
        #expect(guide.contains("\"id\"") && guide.contains("\"content\""))
        #expect(guide.contains("pending") && guide.contains("in_progress") && guide.contains("completed"))
    }
}

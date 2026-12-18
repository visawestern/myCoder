import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Project web tool executor — todo_read/todo_write (plan Раздел 12)")
struct ProjectWebToolTodoTests {

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-webtodo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeExecutor(root: URL) -> ProjectWebToolExecutor {
        ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
    }

    @Test("todo_write persists todos and todo_read returns them")
    func todoWriteThenRead() async throws {
        let root = try makeRoot()
        let exec = makeExecutor(root: root)

        // completed без работы по пункту не принимается (книга, п. 1.5):
        // статус возвращается в in_progress с объяснением.
        let todos = "{\"todos\": [{\"id\": \"1\", \"content\": \"Fix bug\", \"status\": \"pending\"}, {\"id\": \"2\", \"content\": \"Write tests\", \"status\": \"completed\"}]}"
        let writeResult = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": todos]))
        #expect(writeResult.hasPrefix("ok"), "todo_write should succeed, got: \(writeResult)")
        #expect(writeResult.contains("NOT completed without evidence"), "got: \(writeResult)")

        let readResult = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(readResult.contains("Fix bug"), "todo_read should contain first todo")
        #expect(readResult.contains("Write tests"), "todo_read should contain second todo")
        #expect(readResult.contains("pending"), "todo_read should show pending status")
        #expect(readResult.contains("in_progress"), "second todo was downgraded")

        // Вывод списка файлов не доказывает написание тестов.
        _ = await exec.execute(WebToolCall(name: "list_dir", arguments: ["path": "."]))
        let unrelated = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": todos]))
        #expect(unrelated.contains("NOT completed without evidence"))
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: [
            "path": "Tests.swift", "content": "import Testing"
        ]))
        let accepted = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": todos]))
        #expect(accepted.hasPrefix("ok"), "got: \(accepted)")
        #expect(!accepted.contains("NOT completed"), "got: \(accepted)")
        let after = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(after.contains("completed"))
    }

    @Test("taskCreate/taskUpdate: честные ошибки статуса/id и успешное обновление")
    func taskCreateUpdateBranches() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root)

        #expect(exec.taskCreate(content: "x", status: "weird").contains("unknown status"))
        let created = exec.taskCreate(content: "write tests", status: "in_progress")
        #expect(created.hasPrefix("ok: created task"))
        #expect(created.contains("[in_progress]"))
        let id = String(created.split(separator: " ")[3])
        #expect(exec.taskUpdate(id: "missing", content: nil, status: "completed")
            .contains("no task with id"))
        #expect(exec.taskUpdate(id: id, content: nil, status: "weird")
            .contains("unknown status"))
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: [
            "path": "Tests.swift", "content": "import Testing"
        ]))
        let updated = exec.taskUpdate(id: id, content: nil, status: "completed")
        #expect(updated.hasPrefix("ok: updated task"))
        #expect(updated.contains("[completed]"))
        #expect(updated.contains("write tests"))
        let renamed = exec.taskUpdate(id: id, content: "Fix auth", status: "completed")
        #expect(renamed.contains("no evidence of work"))
    }

    @Test("todo_read returns empty message when no todos exist")
    func todoReadEmpty() async throws {
        let root = try makeRoot()
        let exec = makeExecutor(root: root)

        let readResult = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(readResult.contains("no todos") || readResult.contains("empty") || readResult == "[]",
                "todo_read should indicate no todos, got: \(readResult)")
    }

    @Test("todo_write replaces existing todos")
    func todoWriteReplaces() async throws {
        let root = try makeRoot()
        let exec = makeExecutor(root: root)

        let first = "{\"todos\": [{\"id\": \"1\", \"content\": \"First\", \"status\": \"pending\"}]}"
        _ = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": first]))

        let second = "{\"todos\": [{\"id\": \"2\", \"content\": \"Second\", \"status\": \"in_progress\"}]}"
        _ = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": second]))

        let readResult = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(readResult.contains("Second"), "should contain the new todo")
        #expect(!readResult.contains("First"), "should NOT contain the replaced todo")
    }

    @Test("todo_write with invalid JSON returns error with a formatting example")
    func todoWriteInvalidJSON() async throws {
        let root = try makeRoot()
        let exec = makeExecutor(root: root)

        let result = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": "not valid json"]))
        #expect(result.contains("error") || result.contains("invalid"), "invalid JSON should error, got: \(result)")
        // U6: ошибка должна показывать пример корректного форматирования,
        // чтобы модель могла сразу исправить запрос.
        #expect(result.contains("пример"), "ошибка должна содержать пример форматирования, got: \(result)")
        #expect(result.contains("\"id\""), "пример должен показывать поле id, got: \(result)")
        #expect(result.contains("\"content\""), "пример должен показывать поле content, got: \(result)")
    }

    @Test("todo_write с валидным JSON неверной формы пишет пример")
    func todoWriteWrongShapeExample() async throws {
        let root = try makeRoot()
        let exec = makeExecutor(root: root)

        let result = await exec.execute(WebToolCall(name: "todo_write",
                                                    arguments: ["todos": "{\"foo\": \"bar\"}"]))
        #expect(result.contains("пример"), "ошибка формы JSON должна содержать пример, got: \(result)")
        #expect(result.contains("\"todos\""), "пример должен упоминать обёртку todos, got: \(result)")
    }

    // MARK: - P1: Wrapper format round-trip

    @Test("todo_read читает строки чеклиста из основной БД, .mycoder не создаётся")
    func todoReadWrapperFormat() async throws {
        let root = try makeRoot()
        let exec = makeExecutor(root: root)

        try ProjectTodoStore.saveItems(
            [["id": "w1", "content": "Wrapper todo", "status": "pending"]],
            projectPath: root.path, sessionID: nil, isProjectless: false)

        let readResult = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(readResult.contains("Wrapper todo"),
                "todo_read must read DB rows, got: \(readResult)")
        #expect(!FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".mycoder").path))
    }

    @Test("todo_write then todo_read round-trips both formats")
    func todoRoundTripBothFormats() async throws {
        let root = try makeRoot()
        let exec = makeExecutor(root: root)

        // Write via wrapper format
        let wrapper = "{\"todos\": [{\"id\": \"r1\", \"content\": \"Round trip\", \"status\": \"done\"}]}"
        let wr = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": wrapper]))
        #expect(wr.hasPrefix("ok"), "write should succeed: \(wr)")

        // Read should return the todo
        let rd = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(rd.contains("Round trip"), "read after wrapper write must return todos, got: \(rd)")

        // Write via bare array format
        let bare = "[{\"id\": \"r2\", \"content\": \"Bare format\", \"status\": \"pending\"}]"
        let br = await exec.execute(WebToolCall(name: "todo_write", arguments: ["todos": bare]))
        #expect(br.hasPrefix("ok"), "bare write should succeed: \(br)")

        let brd = await exec.execute(WebToolCall(name: "todo_read", arguments: [:]))
        #expect(brd.contains("Bare format"), "read after bare write must return todos, got: \(brd)")
    }
}

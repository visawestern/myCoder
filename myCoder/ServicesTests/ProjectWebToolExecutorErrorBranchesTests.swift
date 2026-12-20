import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

/// Error-ветви `ProjectWebToolExecutor.run` с невалидными аргументами.
/// Изолированный project root + home — без сети и реальной БД.
@Suite("ProjectWebToolExecutor — error-ветви аргументов")
struct ProjectWebToolExecutorErrorBranchesTests {

    private func makeExecutor() throws -> (ProjectWebToolExecutor, URL) {
        let root = try TestDatabaseScratch.directory("pwte-errors")
        return (ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess, homeDirectory: root), root)
    }

    private func call(_ name: String, _ args: [String: String] = [:]) -> WebToolCall {
        WebToolCall(name: name, arguments: args)
    }

    @Test("unknown tool → error: unknown tool")
    func unknownTool() async throws {
        let (ex, _) = try makeExecutor()
        let result = await ex.execute(call("definitely_not_a_tool"))
        #expect(result.hasPrefix("error: unknown tool"))
    }

    @Test("read_file: нет path / нечитаемый файл → error")
    func readFileErrors() async throws {
        let (ex, _) = try makeExecutor()
        #expect(await ex.execute(call("read_file")) == "error: missing path")
        // Файл вне проекта — внешний источник (книга, п. 8.2): ошибка остаётся
        // ошибкой (префикс `error`), исходный текст — внутри обёртки.
        let outside = await ex.execute(call("read_file", ["path": "/no/such/file.txt"]))
        #expect(outside.hasPrefix("error:") && outside.contains("error: cannot read"))
        let img = await ex.execute(call("read_file", ["path": "/no/such.png"]))
        #expect(img.hasPrefix("error:") && img.contains("error: cannot read"))
    }

    @Test("write_file: нет path/content → error")
    func writeFileMissingArgs() async throws {
        let (ex, _) = try makeExecutor()
        #expect(await ex.execute(call("write_file")) == "error: missing path/content")
        #expect(await ex.execute(call("write_file", ["path": "/tmp/x"])) == "error: missing path/content")
    }

    @Test("edit_file: нет old/new и нечитаемый файл → error")
    func editFileErrors() async throws {
        let (ex, _) = try makeExecutor()
        #expect(await ex.execute(call("edit_file")) == "error: missing path/old/new")
        let result = await ex.execute(call("edit_file", ["path": "/no/such", "old": "a", "new": "b"]))
        #expect(result.hasPrefix("error: cannot read"))
    }

    @Test("list_dir нечитаемый → error")
    func listDirError() async throws {
        let (ex, _) = try makeExecutor()
        // Папка вне проекта — внешний источник (книга, п. 8.2): ошибка
        // остаётся ошибкой (префикс `error`), исходный текст — в обёртке.
        let result = await ex.execute(call("list_dir", ["path": "/no/such/dir"]))
        #expect(result.hasPrefix("error:") && result.contains("error: cannot list"))
    }

    @Test("web_search без query → error")
    func webSearchMissingQuery() async throws {
        let (ex, _) = try makeExecutor()
        #expect(await ex.execute(call("web_search")) == "error: missing query")
    }

    @Test("web_fetch невалидный URL → error")
    func webFetchInvalidURL() async throws {
        let (ex, _) = try makeExecutor()
        let result = await ex.execute(call("web_fetch", ["url": "ftp://bad"]))
        #expect(result.contains("error:") || result.contains("http/https"))
    }

    @Test("ask_user внутри executor → пояснение")
    func askUserInsideExecutor() async throws {
        let (ex, _) = try makeExecutor()
        let result = await ex.execute(call("ask_user", ["question": "Q?"]))
        #expect(result.contains("interactively"))
    }

    @Test("todo_write: пустой id/content → error")
    func todoWriteEmptyFields() async throws {
        let (ex, _) = try makeExecutor()
        let badJSON = #"[{"id":"","content":"ok"}]"#
        let result = await ex.execute(call("todo_write", ["todos": badJSON]))
        #expect(result.contains("non-empty"))
    }

    @Test("glob: невалидный паттерн → error")
    func globInvalidPattern() async throws {
        let (ex, _) = try makeExecutor()
        let result = await ex.execute(call("glob", ["pattern": "["]))
        #expect(result.contains("invalid glob"))
    }

    @Test("read_symbol: отсутствующий файл → cannot read")
    func readSymbolMissing() async throws {
        let (ex, _) = try makeExecutor()
        let result = await ex.execute(call("read_symbol", ["path": "/no/such.swift", "name": "X"]))
        #expect(result.contains("error:") || result.contains("No indexed symbol"))
    }

    @Test("browser_fetch без bridge → error")
    func browserFetchNoBridge() async throws {
        let (ex, _) = try makeExecutor()
        let result = await ex.execute(call("browser_fetch", ["url": "https://example.com"]))
        #expect(result.contains("bridge not available"))
    }
}

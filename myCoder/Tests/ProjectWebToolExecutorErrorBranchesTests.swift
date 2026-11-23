import Foundation
import Testing
@testable import myCoder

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
        #expect((await ex.execute(call("read_file", ["path": "/no/such/file.txt"]))).hasPrefix("error: cannot read"))
        let img = await ex.execute(call("read_file", ["path": "/no/such.png"]))
        #expect(img.hasPrefix("error: cannot read"))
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
        let result = await ex.execute(call("list_dir", ["path": "/no/such/dir"]))
        #expect(result.hasPrefix("error: cannot list"))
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
}

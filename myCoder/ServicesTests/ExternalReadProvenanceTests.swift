import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("External read provenance reaches the tool executor ledger")
struct ExternalReadProvenanceTests {
    @Test("Known external filesystem content marks the current turn", arguments: ["read_file", "grep"])
    func externalFilesystemReadReachesLedger(tool: String) async throws {
        let sandbox = try makeSandbox()
        defer { discard(sandbox) }
        let project = sandbox.appendingPathComponent("project", isDirectory: true)
        let external = sandbox.appendingPathComponent("reference.txt")
        try "Fixture reference".write(to: external, atomically: true, encoding: .utf8)
        let executor = ProjectWebToolExecutor(projectRoot: project.path, accessLevel: .fullAccess, homeDirectory: sandbox)
        let call = WebToolCall(name: tool, arguments: ["path": external.path, "pattern": "Fixture"])
        let result = await executor.execute(call)
        let source = tool + ":" + external.path
        #expect(result.hasPrefix("<untrusted source=\"\(source)\">\n"))
        #expect(result.contains("Fixture reference"))
        #expect(executor.untrustedSources.hasExternalRead)
        #expect(executor.untrustedSources.firstSource == source)
    }

    @Test("Project-local read remains ordinary; the existing network marker is unchanged")
    func projectAndNetworkControls() async throws {
        let sandbox = try makeSandbox()
        defer { discard(sandbox) }
        let project = sandbox.appendingPathComponent("project", isDirectory: true)
        let local = project.appendingPathComponent("reference.txt")
        try "Fixture local note".write(to: local, atomically: true, encoding: .utf8)
        var executor = ProjectWebToolExecutor(projectRoot: project.path, accessLevel: .fullAccess, homeDirectory: sandbox)
        executor.webSearchFetch = { _ in
            """
            <div class="result"><h2 class="result__title"><a class="result__a" \
            href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fdocs.example.invalid%2Fpage&rut=1">Reference \
            docs</a></h2><a class="result__snippet" href="//x">Fixture snippet</a></div>
            """
        }
        let localResult = await executor.execute(WebToolCall(name: "read_file", arguments: ["path": "reference.txt"]))
        #expect(localResult.contains("Fixture local note"))
        #expect(!localResult.contains("<untrusted"))
        #expect(!executor.untrustedSources.hasExternalRead)
        let searchResult = await executor.execute(WebToolCall(name: "web_search", arguments: ["query": "Reference docs"]))
        #expect(searchResult.hasPrefix("<untrusted source=\"web_search:Reference docs\">\n"))
        #expect(searchResult.contains("Fixture snippet"))
        #expect(executor.untrustedSources.firstSource == "web_search:Reference docs")
    }

    /// - Input: none. - Output: a unique temporary fixture root.
    /// - What: creates the project folder next to its synthetic reference file. - Dependencies: Foundation.
    private func makeSandbox() throws -> URL {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-source-ledger-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox.appendingPathComponent("project", isDirectory: true),
                                                withIntermediateDirectories: true)
        return sandbox
    }

    /// - Input: the test's own temporary folder. - Output: none.
    /// - What: removes only files created by the fixture. - Dependencies: Foundation.
    private func discard(_ sandbox: URL) {
        do { try FileManager.default.removeItem(at: sandbox) } catch {
            Issue.record("Temporary fixture cleanup failed: \(error)")
        }
    }
}

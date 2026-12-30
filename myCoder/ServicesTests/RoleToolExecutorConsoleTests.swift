import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import SQLite
import MyCoderServicesLogging

@MainActor
@Suite("Role tool console")
struct RoleToolExecutorConsoleTests {
    @Test("A known project read logs start and result to its own chat only")
    func projectReadWritesScopedConsoleRows() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("role-console-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = "Synthetic report ✓"
        try report.write(to: root.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)

        let console = ChatConsole(store: GenerationLogStore())
        let sessionID = "console-fixture-owner"
        let unrelatedID = "console-fixture-neighbour"
        console.store.log(sessionID: unrelatedID, "existing unrelated diagnostic")
        let services = ToolRuntimeServices()
        let db = DatabaseManager.createInMemory()
        try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
        try db.insertSession(id: sessionID, projectId: root.path, title: "Synthetic", directory: root.path)
        let generation = try #require(db.startupReadReceipt)
        let predecessor = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root.path,
            expectedGeneration: generation)
        let registry = try #require(try db.captureRoutedProjectRegistry(predecessor))
        let scope = try #require(CapturedRoutedReaderScope(registry: registry, predecessor: predecessor,
            sessionID: sessionID, isProjectless: false))
        let blocked: Set<String> = ["todo_read", "task_list", "code_search", "read_symbol", "web_fetch", "web_search"]
        let proposed = blocked.union(["read_file"])
        let advertised = RoleToolAccess.capturedReaderTools(for: .planning, proposed: proposed)
        #expect(advertised == ["read_file"])
        let read = RoleToolExecutorFactory.make(scope: scope, role: .planning, allowedTools: proposed,
            current: { (try? db.isRoutedProjectRegistryCurrent(registry)) == true }, console: console, services: services)
        let call = WebToolCall(name: "read_file", arguments: ["path": "report.txt"])

        let result = await read(call)
        #expect(result.contains(report))
        let expected = ["routed tool read_file start", "routed tool read_file result \(result.count) chars"]
        #expect(console.store.entries(sessionID: sessionID).map(\.text) == expected)
        #expect(console.store.entries(sessionID: unrelatedID).map(\.text) == ["existing unrelated diagnostic"])

        let unscoped = RoleToolExecutorFactory.make(scope: nil, role: .planning, allowedTools: ["read_file"],
            current: { true }, console: console, services: services)
        let unscopedResult = await unscoped(call)
        #expect(unscopedResult == CapturedTurnToolAdmission.Refusal.notAdvertised.modelText)
        #expect(!unscopedResult.contains(report))
        let standalone = CapturedRoutedReaderScope(registry: registry, predecessor: predecessor,
            sessionID: sessionID, isProjectless: true)
        #expect(standalone == nil)
        #expect(console.store.entries(sessionID: sessionID).map(\.text) == expected)
        #expect(console.store.entries(sessionID: unrelatedID).map(\.text) == ["existing unrelated diagnostic"])
        // Even a caller passing these unbound storage/web names to the
        // physical factory cannot enter any backend or emit a tool-start event.
        for name in blocked {
            let denied = await read(WebToolCall(name: name, arguments: ["path": "report.txt", "query": "report"]))
            #expect(denied == CapturedTurnToolAdmission.Refusal.notAdvertised.modelText)
        }
        #expect(console.store.entries(sessionID: sessionID).map(\.text) == expected)
        let mcp = WebToolCall(name: "mcp__fixture__read_file", arguments: ["path": "report.txt"])
        let write = WebToolCall(name: "write_file", arguments: ["path": "not-created.txt", "content": "denied"])
        let outside = WebToolCall(name: "read_file", arguments: ["path": "../outside-fixture.txt"])
        #expect(await read(mcp) == CapturedTurnToolAdmission.Refusal.notAdvertised.modelText)
        #expect(await read(write) == CapturedTurnToolAdmission.Refusal.notAdvertised.modelText)
        #expect((await read(outside)).contains("outside the project"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("not-created.txt").path))

        // The actual nested role loop receives the captured physical read, not merely a fake result.
        var requests: [String] = []
        let loop = RoleToolLoop(role: .planning, allowedTools: advertised)
        let answer = try await loop.run(baseInput: "Read the report") { input in
            requests.append(input)
            return ModelRoleResult(text: requests.count == 1
                ? "```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"report.txt\"}}\n```"
                : "Report read", usage: nil)
        } execute: { call in await read(call) }
        #expect(answer.text == "Report read")
        #expect(requests.count == 2)
        #expect(requests.last?.contains(report) == true)
        let sql = try #require(db.db)
        try sql.run("UPDATE projects SET stable_id=? WHERE id=?", UUID().uuidString, root.path)
        #expect(!(try db.isRoutedProjectRegistryCurrent(registry)))
        #expect(await read(call) == ToolCallSkipReason.cancelled.text)
        #expect((await read(call)) != result)
    }
}

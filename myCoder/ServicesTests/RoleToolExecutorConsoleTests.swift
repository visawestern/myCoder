import Foundation
import Testing
import MyCoderCore
import MyCoderServices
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
        let read = RoleToolExecutorFactory.make(projectRoot: root.path, sessionID: sessionID,
                                               console: console, services: services)
        let call = WebToolCall(name: "read_file", arguments: ["path": "report.txt"])

        let result = await read(call)
        #expect(result.contains(report))
        let expected = ["routed tool read_file start", "routed tool read_file result \(result.count) chars"]
        #expect(console.store.entries(sessionID: sessionID).map(\.text) == expected)
        #expect(console.store.entries(sessionID: unrelatedID).map(\.text) == ["existing unrelated diagnostic"])

        let unscoped = RoleToolExecutorFactory.make(projectRoot: root.path, sessionID: nil,
                                                   console: console, services: services)
        let unscopedResult = await unscoped(call)
        #expect(unscopedResult == result)
        #expect(console.store.entries(sessionID: sessionID).map(\.text) == expected)
        #expect(console.store.entries(sessionID: unrelatedID).map(\.text) == ["existing unrelated diagnostic"])
    }
}

import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderUI
import MyCoderTestSupport

@MainActor
@Suite("Usage statistics program database ownership")
struct AppUsageDatabaseIsolationTests {
    private func makeDatabase(model: String, prompt: Int) throws -> DatabaseManager {
        let database = DatabaseManager.createInMemory()
        let chatID = "same-chat"
        try database.insertSession(id: chatID, projectId: ChatSession.standaloneProjectKey,
                                   title: "Usage", directory: ChatSession.standaloneProjectKey)
        try database.insertMessage(id: "same-message", sessionId: chatID, role: "assistant", content: "Answer",
                                   usage: UsageCapture(promptTokens: prompt, completionTokens: 5,
                                                       costUSD: 0.03, modelID: model, providerID: "fixture"))
        return database
    }

    private func makeState(_ database: DatabaseManager, projectHome: URL? = nil) -> AppState {
        AppState(defaults: TestDefaults("usage-db"),
                 databaseBridge: DatabaseBridge(db: database, projectHomeDirectory: projectHome))
    }

    /// - Input: fixture owner home, shared project path, and distinct usage data.
    /// - Output: none.
    /// - What: writes the same session/message IDs into independent SQLite namespaces.
    /// - Dependencies: ProjectDatabaseManager, UsageCapture.
    private func seedProject(home: URL, path: String, model: String, prompt: Int) throws {
        let db = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: home)
        try db.insertSession(id: "same-project-chat", title: "Usage", directory: path)
        try db.insertMessage(id: "same-project-message", sessionId: "same-project-chat",
                             role: "assistant", content: "Answer",
                             usage: UsageCapture(promptTokens: prompt, completionTokens: 9,
                                                 costUSD: 0.04, modelID: model, providerID: "project-fixture"))
    }

    @Test("Default statistics reads each window's program DB, even with matching row IDs")
    func defaultUsesOwningWindow() throws {
        let first = makeState(try makeDatabase(model: "first", prompt: 11))
        let second = makeState(try makeDatabase(model: "second", prompt: 23))
        let empty = makeState(DatabaseManager.createInMemory())

        let firstPoints = first.loadUsageDataPoints()
        let secondPoints = second.loadUsageDataPoints()
        #expect(firstPoints.map(\.model) == ["first"])
        #expect(firstPoints.map(\.promptTokens) == [11])
        #expect(secondPoints.map(\.model) == ["second"])
        #expect(secondPoints.map(\.promptTokens) == [23])
        #expect(empty.loadUsageDataPoints().isEmpty)
    }

    @Test("Explicit program database override does not change the window default")
    func overrideIsOneReadOnly() throws {
        let owner = try makeDatabase(model: "owner", prompt: 31)
        let override = try makeDatabase(model: "override", prompt: 41)
        let state = makeState(owner)

        #expect(state.loadUsageDataPoints(database: override).map(\.model) == ["override"])
        #expect(state.loadUsageDataPoints().map(\.model) == ["owner"])
    }

    @Test("Project totals are also window-owned with identical project paths and row IDs")
    func projectUsageUsesOwningHome() throws {
        // If this path ever regresses to the process default, the legacy
        // resolver must still be on its built-in isolated test home.
        try #require(TestRunDetector.isRunningTests)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-owner-\(UUID().uuidString)", isDirectory: true)
        let homeA = root.appendingPathComponent("a", isDirectory: true)
        let homeB = root.appendingPathComponent("b", isDirectory: true)
        let emptyHome = root.appendingPathComponent("empty", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer {
            for home in [homeA, homeB, emptyHome] {
                ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: home)
            }
            try? FileManager.default.removeItem(at: root)
        }
        try seedProject(home: homeA, path: project.path, model: "project-a", prompt: 101)
        try seedProject(home: homeB, path: project.path, model: "project-b", prompt: 202)

        let first = makeState(try makeDatabase(model: "program-a", prompt: 11), projectHome: homeA)
        let second = makeState(try makeDatabase(model: "program-b", prompt: 22), projectHome: homeB)
        let empty = makeState(DatabaseManager.createInMemory(), projectHome: emptyHome)
        let sameProject = Workspace(id: "same-workspace", name: "Same project", path: project.path)
        for state in [first, second, empty] {
            state.workspaces = [sameProject]
        }

        let a = first.loadUsageDataPoints().sorted { $0.model < $1.model }
        let b = second.loadUsageDataPoints().sorted { $0.model < $1.model }
        #expect(a.map(\.model) == ["program-a", "project-a"])
        #expect(a.map(\.promptTokens) == [11, 101])
        #expect(b.map(\.model) == ["program-b", "project-b"])
        #expect(b.map(\.promptTokens) == [22, 202])
        #expect(empty.loadUsageDataPoints().isEmpty)

        let override = try makeDatabase(model: "override", prompt: 41)
        #expect(first.loadUsageDataPoints(database: override).map(\.model).sorted() == ["override", "project-a"])
    }

}

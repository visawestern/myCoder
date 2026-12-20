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

    private func makeState(_ database: DatabaseManager) -> AppState {
        AppState(defaults: TestDefaults("usage-db"), databaseBridge: DatabaseBridge(db: database))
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
}

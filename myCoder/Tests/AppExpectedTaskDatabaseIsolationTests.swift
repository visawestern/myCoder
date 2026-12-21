import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite("Window expected-task queues keep their own persistent database")
struct AppExpectedTaskDatabaseIsolationTests {
    private func database(for sessionID: String) throws -> DatabaseBridge {
        let bridge = DatabaseBridge(db: .createInMemory())
        bridge.createSession(id: sessionID, projectId: ChatSession.standaloneProjectKey,
                             title: "Fixture", directory: ChatSession.standaloneProjectKey)
        try #require(bridge.sessionExistence(id: sessionID) == true)
        return bridge
    }

    @Test("Default environment persistence, reload, and cancel stay in the owning database")
    func defaultEnvironmentKeepsExpectedTaskOwner() throws {
        let session = "expected-fixture-\(UUID())"
        let first = try database(for: session)
        let second = try database(for: session)
        let firstWindow = AppState(defaults: TestDefaults("expected-owner-a"), databaseBridge: first)
        let secondWindow = AppState(defaults: TestDefaults("expected-owner-b"), databaseBridge: second)
        let id = UUID()

        firstWindow.environment.expectedTasks.add(ExpectedTask(id: id, sessionID: session, text: "first only"))
        #expect(first.expectedTasks(sessionId: session).map(\.text) == ["first only"])
        #expect(second.expectedTasks(sessionId: session).isEmpty)
        secondWindow.environment.expectedTasks.add(ExpectedTask(id: id, sessionID: session, text: "second only"))

        let reloaded = AppState(defaults: TestDefaults("expected-owner-open"), databaseBridge: first)
        reloaded.environment.expectedTasks.load(sessionID: session)
        secondWindow.environment.expectedTasks.load(sessionID: session)
        #expect(reloaded.environment.expectedTasks.tasks(for: session).map(\.text) == ["first only"])
        #expect(secondWindow.environment.expectedTasks.tasks(for: session).map(\.text) == ["second only"])
        reloaded.environment.expectedTasks.cancel(id: id, sessionID: session)

        #expect(first.expectedTasks(sessionId: session).first?.status == .cancelled)
        #expect(second.expectedTasks(sessionId: session).first?.status == .pending)
        #expect(second.expectedTasks(sessionId: session).map(\.text) == ["second only"])
    }

    @Test("Explicit environment recovery marks only its own in-flight rows")
    func crashRecoveryKeepsExpectedTaskOwner() throws {
        let session = "expected-recovery-\(UUID())"
        let first = try database(for: session)
        let second = try database(for: session)
        let id = UUID()
        try first.db.insertExpectedTask(ExpectedTask(id: id, sessionID: session, text: "recover first",
                                                     status: .runningParallel))
        try second.db.insertExpectedTask(ExpectedTask(id: id, sessionID: session, text: "keep running",
                                                      status: .runningParallel))
        let defaults = TestDefaults("expected-recovery")
        let recovered = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: first,
                                       markInterruptedTasks: true)
        let window = AppState(defaults: defaults, databaseBridge: first, environment: recovered)
        #expect(window.environment === recovered)
        #expect(first.expectedTasks(sessionId: session).first?.status == .interrupted)
        #expect(second.expectedTasks(sessionId: session).first?.status == .runningParallel)

        window.environment.expectedTasks.load(sessionID: session)
        #expect(window.environment.expectedTasks.tasks(for: session).map(\.text) == ["recover first"])
        #expect(first.expectedTasks(sessionId: session).first?.status == .deferred)
        #expect(second.expectedTasks(sessionId: session).first?.status == .runningParallel)
    }
}

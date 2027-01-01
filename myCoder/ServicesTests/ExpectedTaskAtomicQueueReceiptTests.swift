import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Expected directive consumption survives lost acknowledgement")
struct ExpectedTaskAtomicQueueReceiptTests {
    @Test("The durable human and done task commit together; restart cannot queue another human")
    func lostAcknowledgementCannotDuplicateAfterRestart() throws {
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
        try #require(AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/synthetic/atomic-ack", session = "atomic-ack"
        try db.insertProject(id: directory, name: "Synthetic", path: directory)
        try db.insertSession(id: session, projectId: directory, title: "Synthetic", directory: directory)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let original = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: session, text: "One directive", status: .queuedInline)
        original.add(task)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory,
            expectedGeneration: generation)
        let settlement = try #require(QueuedExpectedTaskSettlement(task: task, scope: scope, database: db))
        let history = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        let human = Message(id: "one-durable-human", role: .user, content: task.text, parts: [.text(task.text)])
        var acknowledgements = 0
        let result = history.appendQueuedUserAfterCommit(human, scope: scope, expectedTaskSettlement: settlement,
            isClaimCurrent: { true }, acknowledge: {
                acknowledgements += 1
                #expect(bridge.expectedTasks(sessionId: session).first?.status == .done)
                #expect((try? db.getMessagesBySession(sessionId: session).map(\.id)) == [human.id])
                return false
            })
        #expect(result == .committedWithoutAcknowledgement)
        #expect(acknowledgements == 1)
        let reopened = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        reopened.load(sessionID: session)
        let queue = MessageQueue()
        #expect(reopened.task(id: task.id)?.status == .done)
        #expect(!queue.restoreInline(reopened.tasks(for: session), type: .build))
        #expect(queue.pendingMessages.isEmpty)
        #expect(try db.getMessagesBySession(sessionId: session).map(\.id) == [human.id])
    }

    @Test("Changing the original saved route prevents the old worker's terminal status publication")
    func retiredOwnerCannotMarkParentDone() throws {
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
        try #require(AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/synthetic/parent-route", session = "parent-route"
        let model = "original-model", provider = "original-provider"
        try db.insertProject(id: directory, name: "Synthetic", path: directory)
        try db.insertSession(id: session, projectId: directory, title: "Synthetic", directory: directory,
            modelId: model, providerId: provider)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: session, text: "One directive", status: .verifying)
        store.add(task)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory,
            expectedGeneration: generation)
        let witness = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil, expectedGeneration: generation)
        let route = try #require(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .verifying))
        let owner = ExpectedTaskChildOwner(scope: scope, persisted: witness, taskID: task.id, authoredText: task.text,
            createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970), route: route)
        _ = try db.updateSessionModel(sessionId: session, modelId: model, providerId: "new-provider")
        let outcome = store.update(id: task.id, sessionID: session, expected: task, owner: owner) {
            _ = ExpectedTaskStatusLogic.transition(&$0, to: .done)
        }
        #expect(!outcome)
        #expect(store.task(id: task.id)?.status == .verifying)
        #expect(bridge.expectedTasks(sessionId: session).first?.status == .verifying)
    }
}

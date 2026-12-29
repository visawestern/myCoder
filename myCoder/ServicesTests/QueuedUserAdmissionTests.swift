import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Saved queue user admission commits before acknowledgement")
struct QueuedUserAdmissionTests {
    @Test func duplicateRowFailureRetainsExactQueueAndTaskUntilFreshCommittedReceipt() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/queue-receipt-" + UUID().uuidString
        let session = "saved"
        try db.insertProject(id: directory, name: "fixture", path: directory)
        try db.insertSession(id: session, projectId: directory, title: "fixture", directory: directory)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory,
                                                   expectedGeneration: generation)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = session
        let tasks = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: session, text: "new request", status: .queuedInline)
        tasks.add(task)
        let queue = MessageQueue()
        #expect(queue.restoreInline([task], type: .build))
        queue.setOnProcess(waitsForAdmission: true) { _ in }
        queue.processNext()
        let item = try #require(queue.pendingMessages.first)
        let stale = try #require(queue.processingClaim(for: item.id))
        #expect(queue.canAcknowledgeProcessing(stale))
        try db.insertMessage(id: "collision", sessionId: session, role: "user", content: "original")
        let failed = queue.appendCommittedQueuedUser(.init(id: "collision", role: .user, content: item.text),
            item: item, claim: stale, scope: scope, history: store, expectedTasks: tasks)
        #expect(failed == .notCommitted)
        #expect(queue.pendingMessages.map(\.id) == [item.id])
        #expect(tasks.task(id: task.id)?.status == .queuedInline)
        #expect(store.messages(in: session).isEmpty)
        let failedRows = try db.getMessagesBySession(sessionId: session)
        #expect(failedRows.map(\.content) == ["original"])
        #expect(!queue.finishProcessing(stale))
        queue.processNext()
        let current = try #require(queue.processingClaim(for: item.id))
        #expect(current != stale)
        let fresh = Message(id: "fresh", role: .user, content: item.text, parts: [.text(item.text)])
        let rejected = queue.appendCommittedQueuedUser(fresh, item: item, claim: stale,
            scope: scope, history: store, expectedTasks: tasks)
        #expect(rejected == .notCommitted)
        #expect(bridge.messageCount(sessionId: session) == 1)
        let accepted = queue.appendCommittedQueuedUser(fresh, item: item, claim: current,
            scope: scope, history: store, expectedTasks: tasks)
        #expect(accepted == .committedAndAcknowledged)
        #expect(queue.isEmpty)
        #expect(queue.finishProcessing(current))
        #expect(bridge.messageCount(sessionId: session) == 2)
        #expect(store.messages(in: session).map(\.id) == [fresh.id])
        let parts = try db.getMessageParts(messageId: fresh.id)
        #expect(parts.count == 1)
        #expect(parts.first?.content == item.text)
        let reopened = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        reopened.load(sessionID: session)
        #expect(reopened.task(id: task.id)?.status == .done)
    }

    @Test func foreignExpectedTaskCannotAuthorizeSavedQueueUserRow() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/queue-foreign-task-" + UUID().uuidString
        try db.insertProject(id: directory, name: "fixture", path: directory)
        for chat in ["saved", "foreign"] {
            try db.insertSession(id: chat, projectId: directory, title: chat, directory: directory)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: "saved", expectedDirectory: directory,
                                                   expectedGeneration: generation)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        let tasks = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let foreign = ExpectedTask(sessionID: "foreign", text: "same text", status: .queuedInline)
        tasks.add(foreign)
        let queue = MessageQueue()
        queue.enqueue(text: foreign.text, type: .build, sessionID: "saved", expectedTaskID: foreign.id)
        queue.setOnProcess(waitsForAdmission: true) { _ in }
        queue.processNext()
        let item = try #require(queue.pendingMessages.first)
        let claim = try #require(queue.processingClaim(for: item.id))
        let result = queue.appendCommittedQueuedUser(.init(id: "denied", role: .user, content: item.text),
            item: item, claim: claim, scope: scope, history: store, expectedTasks: tasks)
        #expect(result == .notCommitted)
        #expect(bridge.messageCount(sessionId: "saved") == 0)
        #expect(store.messages(in: "saved").isEmpty)
        #expect(queue.pendingMessages.map(\.id) == [item.id])
        #expect(tasks.task(id: foreign.id)?.status == .queuedInline)
        #expect(!queue.finishProcessing(claim))
    }

    @Test func unsavedQueueCannotBorrowLaterSelectedSavedChat() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/queue-unsaved-owner-" + UUID().uuidString
        try db.insertProject(id: directory, name: "fixture", path: directory)
        try db.insertSession(id: "B", projectId: directory, title: "other chat", directory: directory)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: "B", expectedDirectory: directory,
                                                   expectedGeneration: generation)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        let tasks = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let queue = MessageQueue()
        queue.enqueue(text: "unsaved old draft", type: .build, sessionID: nil)
        let item = try #require(queue.pendingMessages.first)
        #expect(item.savedChatID == nil)
        store.currentSessionID = "B"
        var received = [UUID]()
        queue.setOnProcess(mayProcess: { $0.savedChatID != nil }, waitsForAdmission: true) { received.append($0.id) }
        queue.processNext()
        #expect(received.isEmpty)
        #expect(queue.pendingMessages.map(\.id) == [item.id])
        // Defense in depth: bypass the UI gate with an exact queue nonce, but
        // an unrelated real saved-chat storage scope is still insufficient.
        queue.setOnProcess(waitsForAdmission: true) { _ in }
        queue.processNext()
        let claim = try #require(queue.processingClaim(for: item.id))
        let denied = queue.appendCommittedQueuedUser(.init(id: "denied", role: .user, content: item.text),
            item: item, claim: claim, scope: scope, history: store, expectedTasks: tasks)
        #expect(denied == .notCommitted)
        #expect(bridge.messageCount(sessionId: "B") == 0)
        #expect(store.messages(in: "B").isEmpty)
        #expect(queue.pendingMessages.map(\.id) == [item.id])
        #expect(!queue.finishProcessing(claim))
    }

    @Test func committedWithoutAcknowledgementCannotBeAutomaticallyOrForciblyRepeated() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/queue-lost-ack-" + UUID().uuidString
        let session = "saved"
        try db.insertProject(id: directory, name: "fixture", path: directory)
        try db.insertSession(id: session, projectId: directory, title: "fixture", directory: directory)
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory,
                                                   expectedGeneration: generation)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        let queue = MessageQueue()
        queue.enqueue(text: "saved but not acknowledged", type: .build, sessionID: session)
        queue.enqueue(text: "independent next", type: .build, sessionID: session)
        let first = try #require(queue.pendingMessages.first), next = try #require(queue.pendingMessages.last)
        var seen = [UUID]()
        queue.setOnProcess(waitsForAdmission: true) { seen.append($0.id) }
        queue.processNext()
        let claim = try #require(queue.processingClaim(for: first.id))
        let row = Message(id: "saved-row", role: .user, content: first.text)
        let outcome = store.appendQueuedUserAfterCommit(row, scope: scope,
            isClaimCurrent: { queue.canAcknowledgeProcessing(claim) }, acknowledge: { false })
        #expect(outcome == .committedWithoutAcknowledgement)
        queue.holdCommittedWithoutAcknowledgement(claim, outcome: outcome)
        #expect(!queue.canAcknowledgeProcessing(claim))
        #expect(queue.finishProcessingAfterReservationRelease(claim))
        #expect(queue.reserveForcedProcessing(id: first.id, stop: {}) == nil)
        queue.processNext()
        #expect(seen == [first.id, next.id])
        #expect(queue.pendingMessages.map(\.id) == [first.id, next.id])
        #expect(bridge.messageCount(sessionId: session) == 1)
    }
}

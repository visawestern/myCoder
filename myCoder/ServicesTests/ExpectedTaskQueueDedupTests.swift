import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Expected task queue: synchronous duplicate publication")
struct ExpectedTaskQueueDedupTests {
    @Test("A reentrant queue observer cannot restore or directly enqueue an in-flight expected task")
    func reentrantEnqueue() throws {
        let queue = MessageQueue()
        let task = ExpectedTask(sessionID: "same-chat", text: "one directive", status: .queuedInline)
        var observed = false
        var restored: Bool?
        let observer = queue.$pendingMessages.sink { items in
            guard !observed, items.contains(where: { $0.expectedTaskID == task.id }) else { return }
            observed = true
            restored = queue.restoreInline([task], type: .plan)
        }
        defer { observer.cancel() }
        queue.enqueue(text: task.text, type: .build, sessionID: task.sessionID, expectedTaskID: task.id)
        #expect(observed && restored == false)
        #expect(queue.pendingMessages.count == 1)
        #expect(queue.pendingMessages.first?.type == .build)
        queue.enqueue(text: task.text, type: .build, sessionID: task.sessionID, expectedTaskID: task.id)
        #expect(queue.pendingMessages.count == 1)
        let independent = ExpectedTask(sessionID: task.sessionID, text: task.text, status: .queuedInline)
        #expect(queue.restoreInline([independent], type: .build))
        #expect(queue.pendingMessages.map(\.expectedTaskID) == [task.id, independent.id])
        queue.enqueue(text: "ordinary repeat", type: .build, sessionID: task.sessionID)
        queue.enqueue(text: "ordinary repeat", type: .build, sessionID: task.sessionID)
        #expect(queue.pendingMessages.count == 4)
    }

    @Test("Two direct enqueues of the same expected task never create duplicate queue items")
    func directDuplicate() {
        let queue = MessageQueue()
        let task = ExpectedTask(sessionID: "same-chat", text: "once", status: .queuedInline)
        queue.enqueue(text: task.text, type: .build, sessionID: task.sessionID, expectedTaskID: task.id)
        queue.enqueue(text: task.text, type: .plan, sessionID: task.sessionID, expectedTaskID: task.id)
        #expect(queue.pendingMessages.count == 1)
        #expect(queue.pendingMessages.first?.type == .build)
    }

    @Test("A task-store observer cannot recreate a durably committed inline directive")
    func reentrantCommitAcknowledgement() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/synthetic/expected-queue"
        let session = "same-chat"
        try db.insertProject(id: directory, name: "Fixture", path: directory)
        try db.insertSession(id: session, projectId: directory, title: "Fixture", directory: directory)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory,
            expectedGeneration: generation)
        let history = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: session, text: "once", status: .queuedInline)
        store.add(task)
        let queue = MessageQueue()
        #expect(queue.restoreInline([task], type: .build))
        queue.setOnProcess(waitsForAdmission: true) { _ in }
        queue.processNext()
        let item = try #require(queue.pendingMessages.first)
        let claim = try #require(queue.processingClaim(for: item.id))
        var restored: Bool?
        let observer = store.$tasksBySessionID.sink { published in
            guard published[session]?.first?.status == .done, restored == nil else { return }
            #expect(queue.pendingMessages.isEmpty)
            #expect(store.task(id: task.id)?.status == .queuedInline)
            restored = queue.restoreInline([task], type: .build)
        }
        defer { observer.cancel() }
        let human = Message(id: "one-user-row", role: .user, content: task.text, parts: [.text(task.text)])
        let result = queue.appendCommittedQueuedUser(human, item: item, claim: claim, scope: scope,
            history: history, expectedTasks: store)
        #expect(result == .committedAndAcknowledged)
        #expect(restored == false)
        #expect(queue.pendingMessages.isEmpty)
        #expect(store.task(id: task.id)?.status == .done)
        #expect(try db.getMessagesBySession(sessionId: session).map(\.id) == [human.id])
    }

    @Test("Settlement never borrows another session or a changed queued payload")
    func exactSettlementOwner() throws {
        let db = DatabaseManager.createInMemory()
        let directory = "/synthetic/expected-settle"
        try db.insertProject(id: directory, name: "Fixture", path: directory)
        try db.insertSession(id: "saved", projectId: directory, title: "Fixture", directory: directory)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: "saved", text: "exact", status: .queuedInline)
        store.add(task)
        for (session, text) in [(nil as String?, task.text), ("other", task.text), ("saved", "other")] {
            let item = QueuedMessage(text: text, files: [], images: [], type: .build,
                sessionID: session, expectedTaskID: task.id)
            store.settleQueuedDirective(item, as: .done)
            #expect(store.task(id: task.id)?.status == .queuedInline)
        }
        let correct = QueuedMessage(text: task.text, files: [], images: [], type: .build,
            sessionID: task.sessionID, expectedTaskID: task.id)
        store.settleQueuedDirective(correct, as: .done)
        #expect(store.task(id: task.id)?.status == .done)

        let running = ExpectedTask(sessionID: task.sessionID, text: "already parallel", status: .runningParallel)
        store.add(running)
        let stale = QueuedMessage(text: running.text, files: [], images: [], type: .build,
            sessionID: running.sessionID, expectedTaskID: running.id)
        store.settleQueuedDirective(stale, as: .cancelled)
        #expect(store.task(id: running.id)?.status == .runningParallel)
    }

    @Test("Discard callbacks cannot requeue the same removed directive, including a multi-item cancellation")
    func reentrantDiscard() {
        let queue = MessageQueue()
        let tasks = (0..<2).map { ExpectedTask(sessionID: "same-chat", text: "task \($0)", status: .queuedInline) }
        var outcomes: [Bool] = []
        queue.setOnDiscard { _ in outcomes.append(queue.restoreInline(tasks, type: .build)) }
        #expect(queue.restoreInline(tasks, type: .build))
        queue.cancelPending(id: queue.pendingMessages[0].id)
        #expect(outcomes == [false] && queue.pendingMessages.count == 1)
        #expect(queue.restoreInline([tasks[0]], type: .build)) // new explicit recovery, outside publication
        queue.cancelAll()
        #expect(outcomes == [false, false, false])
        #expect(queue.pendingMessages.isEmpty)
    }
}

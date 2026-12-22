import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("ExpectedTask store and intake", .serialized)
struct ExpectedTaskStoreTests {

    private func makeSetup(markInterrupted: Bool = false)
        throws -> (bridge: DatabaseBridge, store: ExpectedTaskStore) {
        let db = DatabaseManager(inMemory: true)
        try db.insertProject(id: "p1", name: "P", path: "/tmp/p1")
        try db.insertSession(id: "s1", projectId: "p1", title: "Chat", directory: "/tmp/p1")
        let bridge = DatabaseBridge(db: db)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: markInterrupted)
        return (bridge, store)
    }

    private func task(_ text: String = "Do it",
                      status: ExpectedTask.Status = .pending) -> ExpectedTask {
        ExpectedTask(sessionID: "s1", text: text, status: status)
    }

    @Test("only orchestrator mode turns a busy send into an expected task")
    func intakeDecision() {
        #expect(ExpectedTaskIntakeLogic.shouldCreateExpectedTask(isLoading: true, mode: .orchestrator))
        #expect(!ExpectedTaskIntakeLogic.shouldCreateExpectedTask(isLoading: true, mode: .normal))
        #expect(!ExpectedTaskIntakeLogic.shouldCreateExpectedTask(isLoading: true, mode: .pointContext))
        #expect(!ExpectedTaskIntakeLogic.shouldCreateExpectedTask(isLoading: false, mode: .orchestrator))
    }

    @Test("add publishes and persists immediately")
    func addPersists() throws {
        let (bridge, store) = try makeSetup()
        let new = task()
        store.add(new)

        #expect(store.tasks(for: "s1").map(\.id) == [new.id])
        #expect(bridge.expectedTasks(sessionId: "s1").map(\.id) == [new.id])
    }

    @Test("update writes the new status through to the database")
    func updatePersists() throws {
        let (bridge, store) = try makeSetup()
        var new = task()
        store.add(new)

        new.status = .deferred
        store.update(id: new.id, sessionID: "s1") { $0.status = .deferred }
        #expect(store.tasks(for: "s1").first?.status == .deferred)
        #expect(bridge.expectedTasks(sessionId: "s1").first?.status == .deferred)
    }

    @Test("cancel is a legal transition to a terminal status")
    func cancel() throws {
        let (_, store) = try makeSetup()
        let new = task()
        store.add(new)
        store.cancel(id: new.id, sessionID: "s1")
        #expect(store.tasks(for: "s1").first?.status == .cancelled)
    }

    @Test("interrupted tasks recover to deferred on load (F-ET-3)")
    func interruptedRecoversOnLoad() throws {
        let (bridge, first) = try makeSetup()
        let new = task()
        first.add(new)
        // Эмулируем крах посреди работы: в БД статус running, стор перезапущен —
        // markInterrupted переводит его в interrupted, load обязан восстановить.
        first.update(id: new.id, sessionID: "s1") { $0.status = .runningParallel }

        let second = ExpectedTaskStore(bridge: bridge, markInterrupted: true)
        second.load(sessionID: "s1")

        #expect(second.tasks(for: "s1").first?.status == .deferred)
        #expect(bridge.expectedTasks(sessionId: "s1").first?.status == .deferred)
    }

    @Test("Interrupted visible work is assessed while busy and admitted on the next idle checkpoint")
    func reevaluateIncludesInterrupted() throws {
        let (bridge, store) = try makeSetup()
        let otherID = "s2"
        let busyOtherID = "s3"
        for other in [otherID, busyOtherID] {
            try bridge.db.insertSession(id: other, projectId: "p1", title: other, directory: "/tmp/p1")
        }

        var interrupted = task("Resume after restart", status: .interrupted)
        interrupted.deferTrigger = .afterMainTurn
        store.add(interrupted)
        let queued = task("Rebuild previously waiting", status: .queuedInline)
        store.add(queued)
        store.add(task("Already done", status: .done))

        var otherReady = ExpectedTask(sessionID: otherID, text: "Ready in another chat", status: .deferred)
        otherReady.deferTrigger = .afterMainTurn
        store.add(otherReady)
        var otherInterrupted = ExpectedTask(sessionID: otherID, text: "Interrupted in another chat", status: .interrupted)
        otherInterrupted.deferTrigger = .afterMainTurn
        store.add(otherInterrupted)
        var otherBusy = ExpectedTask(sessionID: busyOtherID, text: "Wait in another chat", status: .deferred)
        otherBusy.deferTrigger = .afterMainTurn
        store.add(otherBusy)

        let queue = MessageQueue()
        var calls: [String] = []
        func checkpoint(visibleBusy: Bool) {
            store.reevaluateDeferred(
                in: "s1",
                snapshot: { task in
                    ChatWorkStateService.snapshot(
                        sessionID: task.sessionID,
                        isLoading: task.sessionID == busyOtherID || (task.sessionID == "s1" && visibleBusy),
                        messages: []
                    )
                },
                executeInline: { calls.append("inline:\($0.text)") },
                assess: { calls.append("assess:\($0.text)") },
                restoreQueue: { _ = queue.restoreInline($0, type: .plan) }
            )
        }

        checkpoint(visibleBusy: true)
        #expect(calls == ["inline:Ready in another chat", "assess:Resume after restart"])
        #expect(queue.pendingMessages.map(\.expectedTaskID) == [queued.id])
        #expect(queue.pendingMessages.map(\.sessionID) == ["s1"])

        store.update(id: otherReady.id, sessionID: otherID) { $0.status = .done }
        calls.removeAll()
        checkpoint(visibleBusy: false)
        #expect(calls == ["inline:Resume after restart"])
        #expect(queue.pendingMessages.map(\.expectedTaskID) == [queued.id])
        #expect(bridge.expectedTasks(sessionId: "s1").first { $0.id == interrupted.id }?.status == .interrupted)
    }

    @Test("defer trigger persists through the store (owner 2026-12-11)")
    func deferTriggerRoundTrip() throws {
        let (bridge, store) = try makeSetup()
        var new = task(status: .deferred)
        new.deferTrigger = .afterMainTurn
        store.add(new)
        let reloaded = try #require(bridge.expectedTasks(sessionId: "s1").first)
        #expect(reloaded.deferTrigger == .afterMainTurn)
    }

    @Test("a fresh store restores the queue from disk")
    func restore() throws {
        let (bridge, first) = try makeSetup()
        first.add(task("one"))
        first.add(task("two"))

        let second = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        second.load(sessionID: "s1")
        #expect(second.tasks(for: "s1").map(\.text) == ["one", "two"])
    }

    @Test("active tasks exclude terminal ones")
    func activeOnly() throws {
        let (_, store) = try makeSetup()
        store.add(task(status: .runningParallel))
        store.add(task(status: .done))
        store.add(task(status: .cancelled))

        #expect(store.allActiveTasks().map(\.status) == [.runningParallel])
    }

    @Test("in-flight rows from a crashed run recover to deferred on load (F-ET-3)")
    func interruptedOnInit() throws {
        let (bridge, pre) = try makeSetup()
        pre.add(task(status: .runningParallel))

        let afterCrash = ExpectedTaskStore(bridge: bridge, markInterrupted: true)
        afterCrash.load(sessionID: "s1")
        // Раньше: .interrupted навсегда. Теперь load восстанавливает
        // interrupted→assessing→deferred, и reevaluate подбирает директиву.
        #expect(afterCrash.tasks(for: "s1").first?.status == .deferred)
    }
}

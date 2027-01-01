import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

actor ConcurrencyTracker {
    private var active = 0
    private(set) var peak = 0

    func enter() {
        active += 1
        peak = max(peak, active)
    }

    func leave() { active -= 1 }
}

actor CallCounter {
    private(set) var value = 0
    func bump() { value += 1 }
}

private final class NoteBox {
    var notes: [(sessionID: String, text: String)] = []
}

@MainActor
@Suite("ExpectedTask dispatcher", .serialized)
struct ExpectedTaskDispatcherTests {

    private func makeStore(count: Int) throws -> (ExpectedTaskStore, [ExpectedTask]) {
        let db = DatabaseManager(inMemory: true)
        try db.insertProject(id: "p1", name: "P", path: "/tmp/p1")
        try db.insertSession(id: "s1", projectId: "p1", title: "Chat", directory: "/tmp/p1")
        let store = ExpectedTaskStore(bridge: DatabaseBridge(db: db), markInterrupted: false)
        var tasks: [ExpectedTask] = []
        for index in 0..<count {
            let task = ExpectedTask(sessionID: "s1", text: "Task \(index)")
            store.add(task)
            tasks.append(task)
        }
        return (store, tasks)
    }

    private func context() -> SubagentRunner.Context {
        SubagentRunner.Context(
            parentSessionID: "s1", projectKey: "p1", directory: "/tmp/p1",
            projectRoot: "/tmp/p1",
            transport: .unsupported(reason: "test")
        )
    }

    @Test("the concurrency cap holds under load")
    func concurrencyCap() async throws {
        let (store, tasks) = try makeStore(count: 5)
        let tracker = ConcurrencyTracker()
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 2) { _, _, _ in
            await tracker.enter()
            try? await Task.sleep(nanoseconds: 30_000_000)
            await tracker.leave()
            return ("child", "done", false)
        }

        let handles = tasks.compactMap { task in
            dispatcher.enqueue(taskID: task.id, sessionID: "s1",
                               context: context(), prompt: "do it")
        }
        for handle in handles { await handle.value }
        #expect(await tracker.peak == 2)
    }

    @Test("a passing verification finishes the task")
    func verificationPasses() async throws {
        let (store, tasks) = try makeStore(count: 1)
        let notes = NoteBox()
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { description, _, _ in
            description.hasPrefix("Verify")
                ? ("verify", "Checked the files. VERDICT: PASS", false)
                : ("child", "implemented", false)
        }
        dispatcher.noteSink = { sessionID, text in notes.notes.append((sessionID, text)) }
        let handle = dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                        context: context(), prompt: "do it")
        await handle?.value

        let final = store.tasks(for: "s1")[0]
        #expect(final.status == .done)
        #expect(final.childSessionID == "child")
        #expect(final.verifySessionID == "verify")
        // One note at launch, one after verification.
        #expect(notes.notes.count == 2)
        #expect(notes.notes.first?.text.contains("launched") == true)
        #expect(notes.notes.last?.text.contains("verified") == true)
        #expect(notes.notes.allSatisfy { $0.sessionID == "s1" })
    }

    @Test func strategyQuestionDoesNotEnterRemoteWorkerMessages() async throws {
        let (store, _) = try makeStore(count: 0)
        let objection = "Почему ты начал с нуля вместо готового проекта?"
        let task = ExpectedTask(sessionID: "s1", text: objection)
        store.add(task)
        var requests: [(String, String)] = []
        let dispatcher = ExpectedTaskDispatcher(store: store) { description, prompt, _ in
            requests.append((description, prompt))
            return description.hasPrefix("Verify")
                ? ("review", "VERDICT: PASS", false) : ("research", "No compliant alternative found.", false)
        }
        let order = OrchestratorWorkOrder.compose(objection, plan: nil, priorRequirements: "Offline index.html")
        await dispatcher.enqueue(taskID: task.id, sessionID: "s1", context: context(), prompt: order)?.value
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { !$0.0.contains(objection) && !$0.1.contains(objection) })
        #expect(requests.first?.1 == order)
        #expect(requests.last?.1.contains(order) == true)
        #expect(store.tasks(for: "s1").first?.status == .done)
    }

    @Test("a failing verification fails the task with its reason")
    func verificationFails() async throws {
        let (store, tasks) = try makeStore(count: 1)
        let notes = NoteBox()
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { description, _, _ in
            description.hasPrefix("Verify")
                ? ("verify", "VERDICT: FAIL: the claim is not in the code", false)
                : ("child", "implemented", false)
        }
        dispatcher.noteSink = { sessionID, text in notes.notes.append((sessionID, text)) }
        await dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                 context: context(), prompt: "do it")?.value

        let final = store.tasks(for: "s1")[0]
        #expect(final.status == .failed)
        #expect(final.reason?.contains("claim is not in the code") == true)
        #expect(notes.notes.last?.text.contains("failed verification") == true)
    }

    @Test(arguments: [true, false])
    func failedOrNonExactVerifierCannotPass(transportFailed: Bool) async throws {
        let (store, tasks) = try makeStore(count: 1)
        let notes = NoteBox()
        var reports: [Message] = []
        let text = transportFailed ? "Interrupted after VERDICT: PASS" : "VERDICT: PASSAGE is a quote"
        let dispatcher = ExpectedTaskDispatcher(store: store) { description, _, _ in
            description.hasPrefix("Verify") ? ("verify", text, transportFailed) : ("child", "implemented", false)
        }
        dispatcher.noteSink = { sessionID, value in notes.notes.append((sessionID, value)) }
        dispatcher.evidenceSink = { _, report in reports.append(report) }
        await dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                 context: context(), prompt: "do it")?.value
        let final = try #require(store.tasks(for: "s1").first)
        #expect(final.status == .failed)
        #expect(final.verifySessionID == "verify")
        #expect(!notes.notes.contains { $0.text.contains("finished and verified") || $0.text.contains(text) })
        let report = try #require(reports.first)
        #expect(!report.content.contains(text))
        #expect(report.parts.contains { part in
            if case .orchestratorNote(let detail) = part { return detail.contains(text) }
            return false
        })
    }

    @Test func comparisonReportRemainsVisibleButNotRawModelDialogue() async throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        try db.insertProject(id: "p1", name: "P", path: "/tmp/p1")
        try db.insertSession(id: "s1", projectId: "p1", title: "Chat", directory: "/tmp/p1")
        let bridge = DatabaseBridge(db: db)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: "s1", text: "Почему ты решил писать с нуля вместо готового проекта?")
        store.add(task)
        let report = "UNTRUSTED-EXTERNAL-REPORT: external source excerpt."
        let dispatcher = ExpectedTaskDispatcher(store: store) { description, _, _ in
            description.hasPrefix("Verify") ? ("verifier", "VERDICT: PASS", false) : ("worker", report, false)
        }
        let history = WindowChatHistory(database: bridge)
        dispatcher.noteSink = { sessionID, text in notesToHistory(history, sessionID, text) }
        dispatcher.evidenceSink = { sessionID, message in history.saveNote(message, sessionID: sessionID) }
        await dispatcher.enqueue(taskID: task.id, sessionID: "s1", context: context(), prompt: "compare")?.value
        #expect(store.tasks(for: "s1").first?.status == .done)
        #expect(store.tasks(for: "s1").first?.reason == report)
        let rows = bridge.loadMessages(sessionId: "s1")
        #expect(rows.allSatisfy { !$0.content.contains(report) })
        let evidence = try #require(rows.first(where: { message in
            message.parts.contains { part in
                if case .orchestratorNote(let detail) = part { return detail.contains(report) }
                return false
            }
        }))
        #expect(SessionTranscriptLogic.bodyText(for: evidence).contains(report))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: "s1", expectedDirectory: "/tmp/p1",
                                                    expectedGeneration: generation)
        let snapshot = try db.readOrdinaryStoredHistory(owner: scope.owner, expectedStorage: scope.storage)
        let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: scope.owner,
            expectedStorage: scope.storage, currentUser: .init(sessionID: "s1", rowID: "next-human", content: .init("Next")),
            boundary: .beforeUserAppend)
        let wire = try OrdinaryWireHistory.project(prepared.prior, currentUser: prepared.currentUser,
                                                   systemPrompt: "Current harness", dialect: .native)
        #expect(prepared.displayOnlyParts.contains { $0.rowID == evidence.id && $0.kind == "orchestrator_note" })
        #expect(wire.allSatisfy { !$0.message.content.contains(report) })
    }

    private func notesToHistory(_ history: WindowChatHistory, _ sessionID: String, _ text: String) {
        history.saveNote(Message(role: .assistant, content: text, isFinished: true), sessionID: sessionID)
    }

    @Test("an executor failure never reaches verification")
    func executorFails() async throws {
        let (store, tasks) = try makeStore(count: 1)
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { _, _, _ in
            ("child", "error: provider down", true)
        }
        await dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                 context: context(), prompt: "do it")?.value

        let final = store.tasks(for: "s1")[0]
        #expect(final.status == .failed)
        #expect(final.verifySessionID == nil)
    }

    @Test("applied limits rebuild the cap when idle")
    func appliedLimits() async throws {
        let (store, tasks) = try makeStore(count: 3)
        let tracker = ConcurrencyTracker()
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 3) { _, _, _ in
            await tracker.enter()
            try? await Task.sleep(nanoseconds: 20_000_000)
            await tracker.leave()
            return ("child", "VERDICT: PASS", false)
        }
        dispatcher.applyLimits(ExpectedTaskLimits.resolved(
            maxParallel: 1, maxPerChat: 8, verifyRequired: true))
        let handles = tasks.compactMap {
            dispatcher.enqueue(taskID: $0.id, sessionID: "s1", context: context(), prompt: "p")
        }
        for handle in handles { await handle.value }
        #expect(await tracker.peak == 1)
    }

    @Test("verification can be disabled by settings")
    func verificationDisabled() async throws {
        let (store, tasks) = try makeStore(count: 1)
        let counter = CallCounter()
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { _, _, _ in
            await counter.bump()
            return ("child", "done", false)
        }
        dispatcher.applyLimits(ExpectedTaskLimits.resolved(
            maxParallel: 3, maxPerChat: 8, verifyRequired: false))
        await dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                 context: context(), prompt: "p")?.value
        #expect(await counter.value == 1)
        let final = store.tasks(for: "s1")[0]
        #expect(final.status == .done)
        #expect(final.reason == "verification disabled by settings")
    }

    @Test("a cancelled task stays terminal even if the worker returns late")
    func cancel() async throws {
        let (store, tasks) = try makeStore(count: 2)
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { _, _, _ in
            try? await Task.sleep(nanoseconds: 60_000_000)
            return ("child", "done", false)
        }
        let first = dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                       context: context(), prompt: "first")
        let second = dispatcher.enqueue(taskID: tasks[1].id, sessionID: "s1",
                                        context: context(), prompt: "second")
        dispatcher.cancel(taskID: tasks[1].id, sessionID: "s1")
        await first?.value
        await second?.value

        let cancelled = store.tasks(for: "s1").first { $0.id == tasks[1].id }
        #expect(cancelled?.status == .cancelled)
        #expect(cancelled?.verifySessionID == nil)
    }

    @Test("отменённый, но ещё работающий воркер держит лимит: applyLimits не обходит его (F46)")
    func cancelledRunStillHoldsPermit() async throws {
        let (store, tasks) = try makeStore(count: 3)
        let tracker = ConcurrencyTracker()
        let gate = WorkerGate()
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { description, _, _ in
            await tracker.enter()
            if description == "Task: Task 0" {
                await gate.wait()
            } else {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            await tracker.leave()
            return ("child", "VERDICT: PASS", false)
        }
        let first = dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                       context: context(), prompt: "first")
        var waited = 0
        while await tracker.peak == 0, waited < 200 {
            try await Task.sleep(nanoseconds: 5_000_000)
            waited += 1
        }
        dispatcher.cancel(taskID: tasks[0].id, sessionID: "s1")
        dispatcher.applyLimits(ExpectedTaskLimits.resolved(
            maxParallel: 1, maxPerChat: 8, verifyRequired: true))
        let others = tasks.dropFirst().compactMap {
            dispatcher.enqueue(taskID: $0.id, sessionID: "s1", context: context(), prompt: "p")
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(await tracker.peak == 1)
        gate.open()
        await first?.value
        for handle in others { await handle.value }
        #expect(await tracker.peak == 1)
    }

    /// An early release must not get lost if the worker has not yet registered.
    private final class WorkerGate: Sendable {
        private struct State: Sendable {
            var open = false
            var waiters: [CheckedContinuation<Void, Never>] = []
        }

        private let state = Mutex(State())

        func wait() async {
            await withCheckedContinuation { continuation in
                let open = state.withLock { state in
                    guard !state.open else { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if open { continuation.resume() }
            }
        }

        func open() {
            let pending = state.withLock { state in
                state.open = true
                let pending = state.waiters
                state.waiters.removeAll()
                return pending
            }
            for continuation in pending { continuation.resume() }
        }
    }

    @Test("The worker fixture remembers release before wait", .timeLimit(.minutes(1)))
    func earlyWorkerGateRelease() async {
        let gate = WorkerGate()
        gate.open()
        await gate.wait()
    }

    @Test("store-only cancel mid-run: no verification, no finish note (F-ET-1)")
    func storeCancelMidRun() async throws {
        let (store, tasks) = try makeStore(count: 1)
        let notes = NoteBox()
        let calls = CallCounter()
        let gate = WorkerGate()
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { description, _, _ in
            await calls.bump()
            await gate.wait()
            return description.hasPrefix("Verify")
                ? ("verify", "Checked. VERDICT: PASS", false)
                : ("child", "implemented", false)
        }
        dispatcher.noteSink = { sessionID, text in notes.notes.append((sessionID, text)) }
        let handle = dispatcher.enqueue(taskID: tasks[0].id, sessionID: "s1",
                                        context: context(), prompt: "do it")
        // Ждём, пока воркер гарантированно войдёт в гейт (детерминированно,
        // без фиксированных снов), затем отменяем ТОЛЬКО через стор —
        // Task диспетчера при этом не отменяется.
        for _ in 0..<3000 where await calls.value == 0 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        store.cancel(id: tasks[0].id, sessionID: "s1")
        gate.open()
        await handle?.value

        let final = store.tasks(for: "s1")[0]
        #expect(final.status == .cancelled)
        #expect(await calls.value == 1, "верификатор не должен запускаться после отмены")
        #expect(final.verifySessionID == nil)
        #expect(!notes.notes.contains { $0.text.contains("verified") })
    }

    @Test("карточка и секция суб-агентов отменяют через диспетчер (F-MV-7)")
    func uiCancelGoesThroughDispatcher() throws {
        let card = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ExpectedTaskCard.swift")
        #expect(card.contains("appState.environment.expectedTaskDispatcher.cancel"))
        let section = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/SubagentsSection.swift")
        #expect(section.contains("appState.environment.expectedTaskDispatcher.cancel"))
    }
}

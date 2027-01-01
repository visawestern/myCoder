import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Expected parent task must actually commit before publishing or consuming", .serialized)
struct ExpectedTaskParentCASTests {
    @MainActor private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let tasks: ExpectedTaskStore
        let session = "parent-cas-chat"
        let directory = "/synthetic/parent-cas"

        init() throws {
            try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
            try #require(AppLog.scopedTestLogDestination != nil)
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            self.db = db
            try db.insertProject(id: directory, name: "Synthetic", path: directory)
            try db.insertSession(id: session, projectId: directory, title: "Synthetic", directory: directory)
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
            self.bridge = bridge
            self.tasks = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        }

        func scope() throws -> OrdinaryStoredHistoryScope {
            try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory,
                expectedGeneration: #require(db.startupReadReceipt))
        }

        func makeTask(_ status: ExpectedTask.Status = .pending) -> ExpectedTask {
            let task = ExpectedTask(sessionID: session, text: "Implement fixture", status: status)
            tasks.add(task)
            return task
        }

        func persisted(_ task: ExpectedTask) -> ExpectedTask? {
            bridge.expectedTasks(sessionId: session).first { $0.id == task.id }
        }

        func context() -> SubagentRunner.Context {
            .init(parentSessionID: session, projectKey: directory, directory: directory,
                projectRoot: directory, transport: .unsupported(reason: "synthetic fake"))
        }
    }

    @Test("SQL refusal and post-update rewrite cannot publish a false green verifier",
          arguments: [false, true])
    func terminalStorageRefusalNeverGreen(rewrite: Bool) async throws {
        let f = try Fixture()
        let task = f.makeTask()
        let sql = try #require(f.db.db)
        if rewrite {
            try sql.execute("""
                CREATE TRIGGER refuse_task_done AFTER UPDATE ON expected_tasks
                WHEN NEW.status='done' BEGIN
                    UPDATE expected_tasks SET status='failed' WHERE id=NEW.id;
                END;
                """)
        } else {
            try sql.execute("""
                CREATE TRIGGER refuse_task_done BEFORE UPDATE ON expected_tasks
                WHEN NEW.status='done' BEGIN SELECT RAISE(ABORT,'synthetic refusal'); END;
                """)
        }
        var calls = 0
        var notes: [String] = []
        let dispatcher = ExpectedTaskDispatcher(store: f.tasks, maxConcurrent: 1) { description, _, _ in
            calls += 1
            return description.hasPrefix("Verify")
                ? ("verifier", "VERDICT: PASS", false) : ("worker", "implemented", false)
        }
        dispatcher.noteSink = { _, note in notes.append(note) }
        let handle = try #require(dispatcher.enqueue(taskID: task.id, sessionID: f.session,
            context: f.context(), prompt: "Implement fixture"))
        await handle.value
        #expect(calls == 2)
        #expect(f.tasks.task(id: task.id)?.status == .verifying)
        #expect(f.persisted(task)?.status == .verifying)
        #expect(f.persisted(task)?.childSessionID == "worker")
        #expect(f.persisted(task)?.verifySessionID == nil)
        #expect(notes.contains { $0.contains("launched") })
        #expect(!notes.contains { $0.contains("✅") || $0.contains("finished and verified") })
    }

    @Test("Stale second store cannot overwrite another store's committed cancellation")
    func staleStoreCannotResurrect() throws {
        let f = try Fixture()
        let task = f.makeTask(.runningParallel)
        let stale = ExpectedTaskStore(bridge: f.bridge, markInterrupted: false)
        stale.load(sessionID: f.session)
        #expect(stale.task(id: task.id)?.status == .runningParallel)
        f.tasks.cancel(id: task.id, sessionID: f.session)
        stale.update(id: task.id, sessionID: f.session) { $0.status = .verifying }
        #expect(f.tasks.task(id: task.id)?.status == .cancelled)
        #expect(f.persisted(task)?.status == .cancelled)
        #expect(stale.task(id: task.id)?.status != .verifying)
    }

    @Test("Refused assessment does not retain a claim nor publish assessing")
    func refusedAssessment() throws {
        let f = try Fixture()
        let task = f.makeTask()
        let sql = try #require(f.db.db)
        try sql.execute("""
            CREATE TRIGGER refuse_task_assessment BEFORE UPDATE ON expected_tasks
            WHEN NEW.status='assessing' BEGIN SELECT RAISE(ABORT,'synthetic refusal'); END;
            """)
        #expect(f.tasks.claimAssessment(task) == nil)
        #expect(!f.tasks.ownsAssessment(task.id))
        #expect(f.tasks.task(id: task.id)?.status == .pending)
        #expect(f.persisted(task)?.status == .pending)
        try sql.execute("DROP TRIGGER refuse_task_assessment")
        #expect(f.tasks.claimAssessment(task) != nil)
        #expect(f.persisted(task)?.status == .assessing)
    }

    @Test("Inline directive rolls back its human row on task refusal or a task trigger altering human bytes",
          arguments: [false, true])
    func queueAtomicRefusal(rewriteHuman: Bool) throws {
        let f = try Fixture()
        let task = f.makeTask(.queuedInline)
        let sql = try #require(f.db.db)
        if rewriteHuman {
            try sql.execute("""
                CREATE TRIGGER refuse_queued_task AFTER UPDATE ON expected_tasks
                WHEN NEW.status='done' BEGIN
                    UPDATE messages SET content='altered' WHERE session_id=NEW.session_id AND role='user';
                END;
                """)
        } else {
            try sql.execute("""
                CREATE TRIGGER refuse_queued_task BEFORE UPDATE ON expected_tasks
                WHEN NEW.status='done' BEGIN SELECT RAISE(ABORT,'synthetic refusal'); END;
                """)
        }
        let scope = try f.scope()
        let history = MessageStore(bridge: f.bridge, initialRenderAppearance: (.black, true))
        let queue = MessageQueue()
        #expect(queue.restoreInline([task], type: .build))
        queue.setOnProcess(waitsForAdmission: true) { _ in }
        queue.processNext()
        let item = try #require(queue.pendingMessages.first)
        let claim = try #require(queue.processingClaim(for: item.id))
        let human = Message(id: "atomic-user-row", role: .user, content: task.text, parts: [.text(task.text)])
        let outcome = queue.appendCommittedQueuedUser(human, item: item, claim: claim, scope: scope,
            history: history, expectedTasks: f.tasks)
        #expect(outcome == .notCommitted)
        #expect(queue.pendingMessages.map(\.id) == [item.id])
        #expect(f.tasks.task(id: task.id)?.status == .queuedInline)
        #expect(f.persisted(task)?.status == .queuedInline)
        #expect(try f.db.getMessagesBySession(sessionId: f.session).isEmpty)
        #expect(history.messages(in: f.session).isEmpty)
    }

    @Test("An expected-task store from another database cannot lend its cache to a human append")
    func foreignStoreCannotConsume() throws {
        let a = try Fixture()
        let b = try Fixture()
        let task = a.makeTask(.queuedInline)
        b.tasks.add(task)
        let history = MessageStore(bridge: b.bridge, initialRenderAppearance: (.black, true))
        let queue = MessageQueue()
        #expect(queue.restoreInline([task], type: .build))
        queue.setOnProcess(waitsForAdmission: true) { _ in }
        queue.processNext()
        let item = try #require(queue.pendingMessages.first)
        let claim = try #require(queue.processingClaim(for: item.id))
        let human = Message(id: "foreign-user", role: .user, content: task.text, parts: [.text(task.text)])
        let outcome = queue.appendCommittedQueuedUser(human, item: item, claim: claim, scope: try b.scope(),
            history: history, expectedTasks: a.tasks)
        #expect(outcome == .notCommitted)
        #expect(a.persisted(task)?.status == .queuedInline)
        #expect(b.persisted(task)?.status == .queuedInline)
        #expect(try a.db.getMessagesBySession(sessionId: a.session).isEmpty)
        #expect(try b.db.getMessagesBySession(sessionId: b.session).isEmpty)
    }
}

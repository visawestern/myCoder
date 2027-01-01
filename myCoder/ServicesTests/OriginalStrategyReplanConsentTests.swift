import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Original genuine-human strategy consent is captured before insertion", .serialized)
struct OriginalStrategyReplanConsentTests {
    @Test("Only narrow affirmative plan-revision imperatives match")
    func exactIntent() {
        for text in ["пересмотри и скорректируй план", "Пожалуйста, пересмотри и скорректируй план!",
                     "review and adjust the plan", "Please reconsider and revise the plan."] {
            #expect(StrategyExplicitReplanIntent.matches(text))
            #expect(OrchestratorWorkOrder.challengesApproach(text))
        }
        for text in ["почему не поискал готовый проект?", "не пересмотри и скорректируй план",
                     "если нужно пересмотри и скорректируй план", "«пересмотри и скорректируй план»",
                     "пересмотри и скорректируй план?", "He said review and adjust the plan",
                     "do not review and adjust the plan", "review and adjust the plan\nthen delete files"] {
            #expect(!StrategyExplicitReplanIntent.matches(text))
        }
    }

    @Test("Actual saved pending task adds one same-owner consent; physical worker claim can consume only once")
    func oneUseCurrent() throws {
        let f = try Fixture()
        defer { f.db.disconnectForReset() }
        let captured = try #require(try f.capture())
        try f.db.insertExpectedTask(f.task)
        let registry = OriginalStrategyReplanConsentRegistry()
        #expect(registry.register(captured, task: f.task, database: f.bridge))
        #expect(!registry.register(captured, task: f.task, database: f.bridge))
        let owner = f.owner()
        let running = try f.activate(owner: owner)
        let first = try #require(registry.consume(task: running, owner: owner, database: f.bridge))
        #expect(first.taskID == f.task.id)
        #expect(registry.consume(task: running, owner: owner, database: f.bridge) == nil)
        #expect(!registry.register(captured, task: f.task, database: f.bridge))
        let physicalCurrent = try f.db.isOriginalStrategyReplanTaskCurrent(first.witness, owner: owner, task: running)
        #expect(physicalCurrent)
    }

    @Test("Generated and queued/API origin, nonplain input and mere question cannot create original consent")
    func noSyntheticConsent() throws {
        let f = try Fixture()
        defer { f.db.disconnectForReset() }
        #expect(try f.capture(source: .generated) == nil)
        #expect(try f.capture(source: .queuedOrAPI) == nil)
        #expect(try f.capture(plain: false) == nil)
        let why = ExpectedTask(sessionID: f.session, text: "Why start from scratch instead of reuse?")
        #expect(try OriginalStrategyReplanCapture.capture(source: .directComposerHuman, plainRequest: true,
            task: why, database: f.bridge, scope: f.scope, persisted: f.persisted) == nil)
        // An already-persisted row cannot be reminted from text that happens to match.
        try f.db.insertExpectedTask(f.task)
        #expect(throws: (any Error).self) { try f.capture() }
    }

    @Test("A route changed before insertion cannot borrow the later model")
    func beforeInsertRouteChanged() throws {
        let f = try Fixture()
        defer { f.db.disconnectForReset() }
        let captured = try #require(try f.capture())
        _ = try f.db.updateSessionModel(sessionId: f.session, modelId: "changed", providerId: "provider")
        try f.db.insertExpectedTask(f.task)
        let registry = OriginalStrategyReplanConsentRegistry()
        #expect(!registry.register(captured, task: f.task, database: f.bridge))
        _ = try f.db.updateSessionModel(sessionId: f.session, modelId: "model", providerId: "provider")
        #expect(!registry.register(captured, task: f.task, database: f.bridge))
    }

    @Test("Same string IDs in a foreign database cannot receive the original capture")
    func foreignBridge() throws {
        let a = try Fixture()
        let b = try Fixture()
        defer {
            a.db.disconnectForReset()
            b.db.disconnectForReset()
        }
        let captured = try #require(try a.capture())
        try a.db.insertExpectedTask(a.task)
        let registry = OriginalStrategyReplanConsentRegistry()
        #expect(!registry.register(captured, task: a.task, database: b.bridge))
        #expect(!registry.register(captured, task: a.task, database: a.bridge))
    }

    @Test("Retired or changed worker owner does not revive after a failed claim")
    func changedOwnerAndRetirement() throws {
        let f = try Fixture()
        defer { f.db.disconnectForReset() }
        let captured = try #require(try f.capture())
        try f.db.insertExpectedTask(f.task)
        let registry = OriginalStrategyReplanConsentRegistry()
        #expect(registry.register(captured, task: f.task, database: f.bridge))
        let original = f.owner()
        _ = try f.db.updateSessionModel(sessionId: f.session, modelId: "changed", providerId: "provider")
        let changed = f.owner(route: .init(providerID: "provider", modelID: "changed"))
        let running = try f.activate(owner: changed)
        #expect(registry.consume(task: running, owner: changed, database: f.bridge) == nil)
        _ = try f.db.updateSessionModel(sessionId: f.session, modelId: "model", providerId: "provider")
        #expect(registry.consume(task: running, owner: original, database: f.bridge) == nil)

        let other = try Fixture()
        defer { other.db.disconnectForReset() }
        let second = try #require(try other.capture())
        try other.db.insertExpectedTask(other.task)
        #expect(registry.register(second, task: other.task, database: other.bridge))
        registry.retire(taskID: other.task.id)
        let owner = other.owner()
        let active = try other.activate(owner: owner)
        #expect(registry.consume(task: active, owner: owner, database: other.bridge) == nil)
    }

    @Test("Actual assessment claim transports consent through its interim parallel-deferred image; genuine deferral or finish retires")
    func realStoreClaimLifecycle() throws {
        let f = try Fixture()
        defer { f.db.disconnectForReset() }
        let store = ExpectedTaskStore(bridge: f.bridge, markInterrupted: false)
        let captured = try #require(try f.capture())
        store.add(f.task)
        #expect(store.originalStrategyReplans.register(captured, task: f.task, database: f.bridge))
        let owner = f.owner()
        let claim = try #require(store.claimAssessment(f.task, owner: owner))
        let assessing = try #require(store.tasks(for: f.session).first)
        #expect(store.update(id: f.task.id, sessionID: f.session, expected: assessing, owner: owner) {
            _ = ExpectedTaskStatusLogic.transition(&$0, to: .deferred)
            $0.disposition = .parallel
        })
        let deferred = try #require(store.tasks(for: f.session).first)
        #expect(store.update(id: f.task.id, sessionID: f.session, expected: deferred, owner: owner) {
            _ = ExpectedTaskStatusLogic.transition(&$0, to: .assessing)
            _ = ExpectedTaskStatusLogic.transition(&$0, to: .runningParallel)
        })
        let running = try #require(store.tasks(for: f.session).first)
        #expect(store.originalStrategyReplans.consume(task: running, owner: owner, database: f.bridge) != nil)
        store.finishAssessment(f.task.id, claim: claim)

        let other = try Fixture()
        defer { other.db.disconnectForReset() }
        let second = ExpectedTaskStore(bridge: other.bridge, markInterrupted: false)
        let intent = try #require(try other.capture())
        second.add(other.task)
        #expect(second.originalStrategyReplans.register(intent, task: other.task, database: other.bridge))
        let secondOwner = other.owner()
        let secondClaim = try #require(second.claimAssessment(other.task, owner: secondOwner))
        let secondAssessing = try #require(second.tasks(for: other.session).first)
        #expect(second.update(id: other.task.id, sessionID: other.session, expected: secondAssessing, owner: secondOwner) {
            _ = ExpectedTaskStatusLogic.transition(&$0, to: .deferred)
            $0.disposition = .deferToCheckpoint
        })
        second.finishAssessment(other.task.id, claim: secondClaim)
        let held = try #require(second.tasks(for: other.session).first)
        let nextClaim = try #require(second.claimAssessment(held, owner: secondOwner))
        let secondRunning = try #require(second.tasks(for: other.session).first)
        #expect(second.update(id: other.task.id, sessionID: other.session, expected: secondRunning, owner: secondOwner) {
            _ = ExpectedTaskStatusLogic.transition(&$0, to: .runningParallel)
        })
        let after = try #require(second.tasks(for: other.session).first)
        #expect(second.originalStrategyReplans.consume(task: after, owner: secondOwner, database: other.bridge) == nil)
        second.finishAssessment(other.task.id, claim: nextClaim)
    }

    enum InsertFault: CaseIterable, Sendable { case ignored, rewritten }

    @Test("Ignored and rewritten physical pending INSERT roll back; no cache/consent means retain original draft",
          arguments: InsertFault.allCases)
    func atomicOriginalInsertRefusal(fault: InsertFault) throws {
        let f = try Fixture(fault: fault)
        defer { f.db.disconnectForReset() }
        let connection = try #require(f.db.db)
        // Prove the fault actually affects SQLite's old unchecked insertion path, not a stale schema-cookie denial.
        let probe = ExpectedTask(sessionID: f.session, text: "old unverified insert")
        try f.db.insertExpectedTask(probe)
        let oldText = try connection.scalar("SELECT text FROM main.expected_tasks WHERE id=?", probe.id.uuidString) as? String
        switch fault {
        case .ignored: #expect(oldText == nil)
        case .rewritten:
            #expect(oldText == "rewritten original")
            try connection.run("DELETE FROM main.expected_tasks WHERE id=?", probe.id.uuidString)
        }
        let store = ExpectedTaskStore(bridge: f.bridge, markInterrupted: false)
        let capture = try #require(try f.capture())
        #expect(!store.addPreparedOriginalStrategyReplan(f.task, capture: capture))
        #expect(store.tasks(for: f.session).isEmpty)
        #expect(f.bridge.expectedTasks(sessionId: f.session).isEmpty)
        #expect(store.task(id: f.task.id) == nil)
        #expect(store.claimAssessment(f.task, owner: f.owner()) == nil)
        #expect(!store.addPreparedOriginalStrategyReplan(f.task, capture: capture))
        let rowCount = try connection.scalar("SELECT count(*) FROM main.expected_tasks WHERE id=?", f.task.id.uuidString) as? Int64
        #expect(rowCount == 0)
    }

    @MainActor private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let root = "/synthetic/original-replan-consent"
        let session = "original-replan-chat"
        let scope: OrdinaryStoredHistoryScope
        let persisted: ComposerLaunchStorageWitness
        let task: ExpectedTask

        init(fault: InsertFault? = nil) throws {
            try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
            let scratch = try #require(AppLog.scopedTestLogDestination)
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            self.db = db
            bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch.deletingLastPathComponent())
            try db.insertProject(id: root, name: "Synthetic", path: root)
            try db.insertSession(id: session, projectId: root, title: "Fixture", directory: root,
                modelId: "model", providerId: "provider")
            if let fault {
                let connection = try #require(db.db)
                switch fault {
                case .ignored:
                    try connection.run("CREATE TRIGGER fixture_ignore_original BEFORE INSERT ON expected_tasks BEGIN SELECT RAISE(IGNORE); END")
                case .rewritten:
                    try connection.run("CREATE TRIGGER fixture_rewrite_original AFTER INSERT ON expected_tasks BEGIN UPDATE expected_tasks SET text='rewritten original' WHERE id=NEW.id; END")
                }
            }
            let generation = try #require(db.startupReadReceipt)
            scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root, expectedGeneration: generation)
            persisted = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil, expectedGeneration: generation)
            task = ExpectedTask(sessionID: session, text: "пересмотри и скорректируй план")
        }

        func capture(source: OriginalStrategyReplanSource = .directComposerHuman, plain: Bool = true)
            throws -> OriginalStrategyReplanCapture? {
            try OriginalStrategyReplanCapture.capture(source: source, plainRequest: plain, task: task,
                database: bridge, scope: scope, persisted: persisted)
        }

        func owner(route: ExpectedTaskOwnerRoute = .init(providerID: "provider", modelID: "model")) -> ExpectedTaskChildOwner {
            .init(scope: scope, persisted: persisted, taskID: task.id, authoredText: task.text,
                  createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970), route: route)
        }

        func activate(owner: ExpectedTaskChildOwner) throws -> ExpectedTask {
            var running = task
            _ = ExpectedTaskStatusLogic.transition(&running, to: .assessing)
            _ = ExpectedTaskStatusLogic.transition(&running, to: .runningParallel)
            let committed = try db.compareAndUpdateExpectedTask(expected: task, replacement: running, owner: owner)
            try #require(committed)
            return running
        }
    }
}

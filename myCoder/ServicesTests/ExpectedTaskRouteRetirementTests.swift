import Combine
import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Retired expected worker only settles its original active parent", .serialized)
struct ExpectedTaskRouteRetirementTests {
    enum Scenario: CaseIterable, Equatable, Sendable {
        case beforeWorker, afterLaunchNote, afterWorker, beforeVerifier, afterVerifier
        case changedPrimary, changedTaskImage, failureWriteRefused, success

        var expectedCalls: Int {
            switch self {
            case .beforeWorker, .afterLaunchNote: return 0
            case .afterWorker, .beforeVerifier, .changedPrimary, .changedTaskImage, .failureWriteRefused: return 1
            case .afterVerifier, .success: return 2
            }
        }

        var shouldCommitFailure: Bool {
            [.beforeWorker, .afterLaunchNote, .afterWorker, .beforeVerifier, .afterVerifier].contains(self)
        }
        var retainsWorker: Bool { [.beforeVerifier, .afterVerifier, .success].contains(self) }
    }

    @MainActor private final class RouteGate {
        var current = true
    }

    @MainActor private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let store: ExpectedTaskStore
        let task: ExpectedTask
        let owner: ExpectedTaskChildOwner
        let root = "/synthetic/expected-retirement"
        let session = "expected-retirement"

        init(refuseFailure: Bool) throws {
            try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
            try #require(AppLog.scopedTestLogDestination != nil)
            db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            try db.insertProject(id: root, name: "Synthetic", path: root)
            try db.insertSession(id: session, projectId: root, title: "Synthetic", directory: root,
                modelId: "original-model", providerId: "original-provider")
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
            store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
            task = ExpectedTask(sessionID: session, text: "Implement fixture")
            store.add(task)
            if refuseFailure {
                let sql = try #require(db.db)
                try sql.execute("""
                    CREATE TRIGGER refuse_retirement BEFORE UPDATE ON expected_tasks
                    WHEN NEW.status='failed' BEGIN SELECT RAISE(ABORT,'synthetic refusal'); END;
                    """)
            }
            let generation = try #require(db.startupReadReceipt)
            let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root,
                expectedGeneration: generation)
            let witness = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
                expectedGeneration: generation)
            let route = try #require(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
                authoredText: task.text, status: .pending))
            owner = .init(scope: scope, persisted: witness, taskID: task.id, authoredText: task.text,
                createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970), route: route)
        }

        func context(_ gate: RouteGate) -> SubagentRunner.Context {
            var context = SubagentRunner.Context(parentSessionID: session, projectKey: root, directory: root,
                projectRoot: root, transport: .unsupported(reason: "scripted fake"))
            context.requestDatabase = bridge
            context.expectedTaskChildOwner = owner
            context.requestAuthorization = {
                guard gate.current else { throw CancellationError() }
            }
            return context
        }

        var persisted: ExpectedTask? { bridge.expectedTasks(sessionId: session).first { $0.id == task.id } }
    }

    @Test("Route revocation at every worker boundary fails only the original checked row",
          arguments: Scenario.allCases)
    func exactRetirement(scenario: Scenario) async throws {
        let f = try Fixture(refuseFailure: scenario == .failureWriteRefused)
        let gate = RouteGate()
        gate.current = scenario != .beforeWorker
        var calls = 0
        var notes: [String] = []
        var evidence: [Message] = []
        let dispatcher = ExpectedTaskDispatcher(store: f.store, maxConcurrent: 1) { description, _, _ in
            calls += 1
            if description.hasPrefix("Verify") {
                if scenario == .afterVerifier { gate.current = false }
                return ("fake-verifier", "VERDICT: PASS", false)
            }
            if scenario == .changedPrimary {
                do {
                    _ = try f.db.updateSessionModel(sessionId: f.session, modelId: "original-model", providerId: "replacement-provider")
                } catch { Issue.record(error) }
            }
            if scenario == .changedTaskImage {
                let changed = f.store.update(id: f.task.id, sessionID: f.session, owner: f.owner) {
                    $0.reason = "Newer same-phase task image"
                }
                #expect(changed)
            }
            if [.afterWorker, .changedPrimary, .changedTaskImage, .failureWriteRefused].contains(scenario) {
                gate.current = false
            }
            return ("fake-worker", "LATE_RESULT_MUST_NOT_BE_ACCEPTED", false)
        }
        dispatcher.noteSink = { _, note in
            notes.append(note)
            if scenario == .afterLaunchNote && note.contains("launched") { gate.current = false }
        }
        dispatcher.evidenceSink = { _, message in evidence.append(message) }
        let observer = f.store.$tasksBySessionID.sink { tasks in
            if scenario == .beforeVerifier && tasks[f.session]?.first?.status == .verifying {
                gate.current = false
            }
        }
        defer { observer.cancel() }
        let handle = try #require(dispatcher.enqueue(taskID: f.task.id, sessionID: f.session,
            context: f.context(gate), prompt: "Implement fixture"))
        await handle.value

        let durable = try #require(f.persisted)
        let cached = try #require(f.store.task(id: f.task.id))
        #expect(calls == scenario.expectedCalls)
        #expect(cached.status == durable.status && cached.reason == durable.reason)
        #expect(cached.childSessionID == durable.childSessionID && cached.verifySessionID == durable.verifySessionID)
        if scenario.shouldCommitFailure {
            #expect(durable.status == .failed && durable.finishedAt != nil)
            #expect(durable.reason == "The captured worker route is no longer available; no late result was accepted.")
            #expect(durable.childSessionID == (scenario.retainsWorker ? "fake-worker" : nil))
            #expect(durable.verifySessionID == nil)
            #expect(!notes.contains { $0.contains("✅") } && evidence.isEmpty)
        } else if scenario == .success {
            #expect(durable.status == .done && durable.childSessionID == "fake-worker")
            #expect(durable.verifySessionID == "fake-verifier")
            #expect(notes.contains { $0.contains("finished and verified") })
        } else {
            // Storage refusal and replaced primary/task image do not permit an
            // old dispatch to assert even a failure on the newer parent.
            #expect(durable.status == .runningParallel && durable.finishedAt == nil)
            #expect(durable.childSessionID == nil && durable.verifySessionID == nil)
            #expect(!notes.contains { $0.contains("✅") } && evidence.isEmpty)
            if scenario == .changedTaskImage { #expect(durable.reason == "Newer same-phase task image") }
            else { #expect(durable.reason == nil) }
        }
    }

    enum DispatchImageMutation: CaseIterable, Equatable, Sendable {
        case launchNote, verifierAuthorization, none
    }

    @MainActor private final class DispatchMutationGate {
        var changed = false
    }

    @Test("No actual worker or verifier POST can borrow a rewritten same-phase task image",
          arguments: DispatchImageMutation.allCases)
    func exactPhysicalDispatch(mutation: DispatchImageMutation) async throws {
        let f = try Fixture(refuseFailure: false)
        let gate = DispatchMutationGate()
        let wire = DispatchWire()
        let endpoint = try #require(URL(string: "https://exact-dispatch.invalid/v1"))
        var context = SubagentRunner.Context(parentSessionID: f.session, projectKey: f.root, directory: f.root,
            projectRoot: f.root, transport: .openAICompatible(baseURL: endpoint, apiKey: "", model: "fixture-model"),
            allowedTools: [])
        context.requestDatabase = f.bridge
        context.expectedTaskChildOwner = f.owner
        context.requestQuotaProviders = []
        context.requestDiagnostics = .init(isEnabled: { false }, log: { _ in })
        context.directTransport = wire
        let tasks = f.store, owner = f.owner, id = f.task.id, session = f.session
        context.requestAuthorization = {
            if mutation == .verifierAuthorization, !gate.changed,
               let actual = tasks.task(id: id), actual.status == .verifying {
                gate.changed = true
                let updated = tasks.update(id: id, sessionID: session, expected: actual, owner: owner) {
                    $0.reason = "Newer verifier-phase image"
                }
                #expect(updated)
            }
            // The original route remains authorized in every case.
        }
        let dispatcher = ExpectedTaskDispatcher(store: tasks, maxConcurrent: 1)
        var notes: [String] = []
        dispatcher.noteSink = { _, note in
            notes.append(note)
            if mutation == .launchNote, note.contains("launched"), !gate.changed,
               let actual = tasks.task(id: id) {
                gate.changed = true
                let updated = tasks.update(id: id, sessionID: session, expected: actual, owner: owner) {
                    $0.reason = "Newer worker-phase image"
                }
                #expect(updated)
            }
        }
        let handle = try #require(dispatcher.enqueue(taskID: id, sessionID: session,
            context: context, prompt: "Implement fixture"))
        await handle.value
        let durable = try #require(f.persisted)
        let children = try f.db.childSessions(parentId: f.session)
        let posts = await wire.posts
        if mutation == .none {
            #expect(posts == 2 && children.count == 2)
            #expect(durable.status == .done && notes.contains { $0.contains("finished and verified") })
            #expect(!gate.changed)
        } else {
            #expect(gate.changed)
            #expect(posts == (mutation == .launchNote ? 0 : 1))
            #expect(children.count == (mutation == .launchNote ? 0 : 1))
            #expect(durable.status == (mutation == .launchNote ? .runningParallel : .verifying))
            #expect(durable.reason == (mutation == .launchNote ? "Newer worker-phase image" : "Newer verifier-phase image"))
            #expect(durable.verifySessionID == nil && !notes.contains { $0.contains("✅") })
        }
    }

    private actor DispatchWire: DirectChatTransport {
        private(set) var posts = 0

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            guard url == "https://exact-dispatch.invalid/v1/chat/completions", posts < 2,
                  headers["Authorization"] == nil else { Issue.record("Unexpected fixture POST"); return nil }
            posts += 1
            let content = posts == 1 ? "Actual checked worker report." : "VERDICT: PASS"
            do {
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [[
                    "message": ["role": "assistant", "content": content], "finish_reason": "stop"
                ]]]))
            } catch { Issue.record(error); return nil }
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            Issue.record("Unexpected fixture GET")
            return nil
        }
    }
}

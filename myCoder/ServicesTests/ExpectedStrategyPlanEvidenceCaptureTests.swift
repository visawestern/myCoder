import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Actual strategy comparison records evidence only against its pre-search plan", .serialized)
struct ExpectedStrategyPlanEvidenceCaptureTests {
    enum Scenario: CaseIterable, Equatable, Sendable {
        case verified, changedBase, missingBase, failedVerifier, syntheticTuple
    }

    @MainActor private final class Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let tasks: ExpectedTaskStore
        let plan: ProjectSpecStore
        let baseRevision: ProjectSpecRevision?
        let task: ExpectedTask
        let owner: ExpectedTaskChildOwner
        let root: String
        let parent: String
        let model: String
        let provider: String
        let objection: String

        init(project: URL, withBase: Bool) throws {
            let projectRoot = ChatSession.normalizedPath(project.path)
            let session = "synthetic-strategy-parent"
            let modelID = "strategy-fixture-model"
            let providerID = "strategy-fixture-provider"
            let authored = "Why start from scratch instead of reuse? EXPECTED_STRATEGY_FIXTURE"
            let manager = DatabaseManager.createInMemory()
            try #require(manager.isInMemory && manager.dbPath == ":memory:")
            try manager.insertProject(id: projectRoot, name: "Synthetic", path: projectRoot)
            try manager.insertSession(id: session, projectId: projectRoot, title: "Synthetic", directory: projectRoot,
                modelId: modelID, providerId: providerID)
            let generation = try #require(manager.startupReadReceipt)
            let cold = try manager.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: projectRoot,
                expectedGeneration: generation)
            _ = try manager.prepareDirectProjectNamespace(before: cold)
            let connection = try #require(manager.db)
            let planStore = ProjectSpecStore(db: connection, prefix: ProjectDatabaseManager.resolveNamespacePrefix(projectPath: projectRoot))
            let now: Int64 = 100
            let base: ProjectSpecRevision?
            if withBase {
                let revision = try planStore.appendRevision(projectID: projectRoot, contentMarkdown: "# Original authored plan",
                    summary: nil, source: "planner", parentRevisionID: nil, createdAt: now)
                let node = ProjectSpecNode(id: "original-node", projectID: projectRoot, revisionID: revision.id,
                    externalKey: "N1", title: "Original task", description: "Original work",
                    kind: "task", status: "pending", sortOrder: 0,
                    acceptanceCriteriaJSON: #"["Original acceptance"]"#, createdAt: now, updatedAt: now)
                try planStore.insertDecomposition(nodes: [node], edges: [])
                base = revision
            } else {
                base = nil
            }
            let bridge = DatabaseBridge(db: manager, projectHomeDirectory: project)
            let taskStore = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
            let expected = ExpectedTask(sessionID: session, text: authored)
            taskStore.add(expected)
            let scope = try manager.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: projectRoot,
                expectedGeneration: generation)
            let persisted = try manager.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
                expectedGeneration: generation)
            let route = try #require(try manager.expectedTaskOwnerRoute(scope: scope, taskID: expected.id,
                authoredText: expected.text, status: .pending))
            self.root = projectRoot
            self.parent = session
            self.model = modelID
            self.provider = providerID
            self.objection = authored
            self.db = manager
            self.bridge = bridge
            self.tasks = taskStore
            self.plan = planStore
            self.baseRevision = base
            self.task = expected
            self.owner = .init(scope: scope, persisted: persisted, taskID: expected.id, authoredText: expected.text,
                createdAtSeconds: Int64(expected.createdAt.timeIntervalSince1970), route: route)
        }

        func changeOriginalPlan() throws {
            try plan.updateNodeStatus(nodeID: "original-node", status: "done", updatedAt: 101)
        }

        func context(_ wire: Wire) throws -> SubagentRunner.Context {
            let endpoint = try #require(URL(string: "https://strategy-capture.invalid/v1"))
            var context = SubagentRunner.Context(parentSessionID: parent, projectKey: root, directory: root,
                projectRoot: root, transport: .openAICompatible(baseURL: endpoint, apiKey: "", model: model),
                allowedTools: [])
            context.requestDatabase = bridge
            context.expectedTaskChildOwner = owner
            let storage = db, original = owner, taskStore = tasks
            context.requestAuthorization = {
                guard let active = taskStore.task(id: original.taskID),
                      [.runningParallel, .verifying].contains(active.status),
                      try storage.isComposerLaunchStorageCurrent(original.persisted),
                      try storage.expectedTaskOwnerRoute(scope: original.scope, taskID: original.taskID,
                        authoredText: original.authoredText, status: active.status) == original.route
                else { throw CancellationError() }
            }
            context.requestQuotaProviders = []
            context.requestDiagnostics = .init(isEnabled: { false }, log: { _ in })
            context.directTransport = wire
            return context
        }
    }

    @Test("Physical worker and verifier persist one evidence-only record, not a new revision",
          arguments: Scenario.allCases)
    func actualDurableCapture(scenario: Scenario) async throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        let log = try #require(AppLog.scopedTestLogDestination)
        let scratch = log.deletingLastPathComponent().deletingLastPathComponent()
        let expectedDefault = scratch.appendingPathComponent("mycoder-tests/default-home").standardizedFileURL
        try #require(WebToolProtocolEmulator.resolvedPath(ProjectDatabaseManager.defaultHomeDirectory.path)
            == WebToolProtocolEmulator.resolvedPath(expectedDefault.path))
        let project = scratch.appendingPathComponent("strategy-evidence-capture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: project) }
            catch { Issue.record("Owned fixture cleanup failed: \(error)") }
        }
        let f = try Fixture(project: project, withBase: scenario != .missingBase)
        defer { f.db.disconnectForReset() }
        let mutate: (@MainActor @Sendable () throws -> Void)?
        if scenario == .changedBase {
            mutate = { @MainActor in try f.changeOriginalPlan() }
        } else {
            mutate = nil
        }
        let wire = Wire(failedVerifier: scenario == .failedVerifier, beforeFirstReply: mutate)
        let dispatcher: ExpectedTaskDispatcher
        if scenario == .syntheticTuple {
            dispatcher = ExpectedTaskDispatcher(store: f.tasks, maxConcurrent: 1) { description, _, _ in
                description.hasPrefix("Verify") ? ("fake-verifier", "VERDICT: PASS", false)
                    : ("fake-worker", Wire.report, false)
            }
        } else {
            dispatcher = ExpectedTaskDispatcher(store: f.tasks, maxConcurrent: 1)
        }
        let assignment = OrchestratorWorkOrder.compose(f.objection, plan: nil, priorRequirements: "Preserve original plan")
        let context = try f.context(wire)
        let handle = try #require(dispatcher.enqueue(taskID: f.task.id, sessionID: f.parent,
            context: context, prompt: assignment))
        await handle.value

        let task = try #require(f.bridge.expectedTasks(sessionId: f.parent).first { $0.id == f.task.id })
        #expect(task.status == (scenario == .failedVerifier ? .failed : .done))
        #expect(await wire.posts == (scenario == .syntheticTuple ? 0 : 2))
        let history = try f.plan.history(projectID: f.root)
        let evidence = history.filter { $0.action == "strategy_evidence_verified" }
        let revisions = try f.plan.revisions(projectID: f.root)
        #expect(revisions.count == (scenario == .missingBase ? 0 : 1))
        if let base = f.baseRevision {
            #expect(revisions.first?.id == base.id)
            let nodes = try f.plan.nodes(revisionID: base.id)
            #expect(nodes.count == 1 && nodes.first?.id == "original-node")
            #expect(nodes.first?.status == (scenario == .changedBase ? "done" : "pending"))
        }
        if scenario == .verified {
            let event = try #require(evidence.first)
            #expect(evidence.count == 1 && history.count == 1)
            #expect(event.actor == "orchestrator" && event.entityID == f.baseRevision?.id)
            #expect(event.id == "strategy-evidence-" + task.id.uuidString)
            let payload = try #require(event.payloadJSON)
            #expect(!payload.contains(Wire.report) && !payload.contains("VERDICT: PASS"))
            let object = try #require(try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
            #expect(object["workerID"] as? String == task.childSessionID)
            #expect(object["verifierID"] as? String == task.verifySessionID)
            #expect(object["baseRevisionID"] as? String == f.baseRevision?.id)
        } else {
            #expect(evidence.isEmpty)
        }
        #expect(!history.contains { $0.action.contains("accept") })
    }

    private actor Wire: DirectChatTransport {
        static let report = "Synthetic independent comparison; retain original work until source and license checks."
        private let failedVerifier: Bool
        private let beforeFirstReply: (@MainActor @Sendable () throws -> Void)?
        private(set) var posts = 0

        init(failedVerifier: Bool, beforeFirstReply: (@MainActor @Sendable () throws -> Void)?) {
            self.failedVerifier = failedVerifier
            self.beforeFirstReply = beforeFirstReply
        }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            guard url == "https://strategy-capture.invalid/v1/chat/completions", posts < 2,
                  headers["Authorization"] == nil else { Issue.record("Unexpected fixture POST"); return nil }
            posts += 1
            do {
                if posts == 1, let beforeFirstReply { try await beforeFirstReply() }
                let content = posts == 1 ? Self.report
                    : (failedVerifier ? "VERDICT: FAIL: source unverified" : "VERDICT: PASS")
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [[
                    "message": ["role": "assistant", "content": content], "finish_reason": "stop"
                ]]]))
            } catch {
                Issue.record(error)
                return nil
            }
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            Issue.record("Unexpected fixture GET")
            return nil
        }
    }
}

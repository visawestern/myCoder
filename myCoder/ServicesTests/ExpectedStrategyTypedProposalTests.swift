import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Actual independently digest-verified typed strategy proposal only", .serialized)
struct ExpectedStrategyTypedProposalTests {
    enum Scenario: CaseIterable, Equatable, Sendable {
        case verified, wrongDigest, missingDigest, malformedBlock, duplicateKey, invalidGraph, changedBase, failedVerifier, noTypedCandidate
        case verifiedAfterClosedFence, openFenceFooter, indentedFooter, lazyQuotedFooter
        case workerOpenFence, workerLazyQuote, workerIndent, workerAfterClosedFence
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

        init(project: URL, withBase: Bool, explicitText: Bool = false,
             originalSource: OriginalStrategyReplanSource? = nil, idleOriginal: Bool = false) throws {
            let projectRoot = ChatSession.normalizedPath(project.path)
            let session = "synthetic-strategy-parent"
            let modelID = "strategy-fixture-model"
            let providerID = "strategy-fixture-provider"
            let authored = explicitText ? "пересмотри и скорректируй план"
                : "Why start from scratch instead of reuse? EXPECTED_STRATEGY_FIXTURE"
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
            let scope = try manager.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: projectRoot,
                expectedGeneration: generation)
            let persisted = try manager.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
                expectedGeneration: generation)
            let original: OriginalStrategyReplanCapture?
            if let originalSource {
                original = try OriginalStrategyReplanCapture.capture(source: originalSource, plainRequest: true,
                    task: expected, database: bridge, scope: scope, persisted: persisted)
            } else {
                original = nil
            }
            if let original {
                let admitted = taskStore.addPreparedOriginalStrategyReplan(expected, capture: original)
                try #require(admitted)
            } else {
                try #require(!idleOriginal)
                taskStore.add(expected)
            }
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

        func context(_ wire: Wire, search: SearchWire) throws -> SubagentRunner.Context {
            let endpoint = try #require(URL(string: "https://strategy-capture.invalid/v1"))
            var context = SubagentRunner.Context(parentSessionID: parent, projectKey: root, directory: root,
                projectRoot: root, transport: .openAICompatible(baseURL: endpoint, apiKey: "", model: model),
                allowedTools: [], toolServices: ToolRuntimeServices(lsp: LSPManager(homeDirectory: URL(fileURLWithPath: root))))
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
            context.strategySearchFetch = { url in try await search.fetch(url) }
            return context
        }
    }


    @Test("Actual worker candidate and verifier digest create only a durable typed review proposal",
          arguments: Scenario.allCases)
    func actualTypedProposal(scenario: Scenario) async throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        let log = try #require(AppLog.scopedTestLogDestination)
        let scratch = log.deletingLastPathComponent().deletingLastPathComponent()
        let expectedDefault = scratch.appendingPathComponent("mycoder-tests/default-home").standardizedFileURL
        try #require(WebToolProtocolEmulator.resolvedPath(ProjectDatabaseManager.defaultHomeDirectory.path)
            == WebToolProtocolEmulator.resolvedPath(expectedDefault.path))
        let project = scratch.appendingPathComponent("strategy-typed-proposal-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: project) }
            catch { Issue.record("Owned fixture cleanup failed: \(error)") }
        }
        let f = try Fixture(project: project, withBase: true)
        defer { f.db.disconnectForReset() }
        let mutate: (@MainActor @Sendable () throws -> Void)?
        if scenario == .changedBase {
            mutate = { @MainActor in try f.changeOriginalPlan() }
        } else {
            mutate = nil
        }
        let wire = try Wire(scenario: scenario, beforeFirstReply: mutate)
        let search = SearchWire()
        let dispatcher = ExpectedTaskDispatcher(store: f.tasks)
        let assignment = OrchestratorWorkOrder.compose(f.objection, plan: nil, priorRequirements: "Preserve original plan")
        let context = try f.context(wire, search: search)
        let handle = try #require(dispatcher.enqueue(taskID: f.task.id, sessionID: f.parent,
            context: context, prompt: assignment))
        await handle.value
        let task = try #require(f.bridge.expectedTasks(sessionId: f.parent).first { $0.id == f.task.id })
        let verifiedProposal = [.verified, .verifiedAfterClosedFence, .workerAfterClosedFence].contains(scenario)
        let passes = verifiedProposal || scenario == .noTypedCandidate
        #expect(task.status == (passes ? .done : .failed))
        let posts = await wire.bodies
        try #require(posts.count == 4)
        let queries = await search.queries
        #expect(queries == [Wire.firstQuery, Wire.secondQuery])
        let inputs = try posts.map(Self.wireText)
        #expect(inputs[0].contains("<untrusted source=\"saved_plan\">"))
        #expect(inputs[0].contains("Original task") && inputs[0].contains("Original acceptance"))
        #expect(inputs[2].contains("<untrusted source=\"saved_plan\">"))
        #expect(!inputs[2].contains("End with exactly one optional fenced strategy_plan_change"))
        let candidateAdmitted = [
            .verified, .wrongDigest, .missingDigest, .failedVerifier,
            .verifiedAfterClosedFence, .openFenceFooter, .indentedFooter, .lazyQuotedFooter, .workerAfterClosedFence
        ].contains(scenario)
        let digest = try StrategyPlanCandidateProof.digest(Wire.change(invalid: false))
        let candidate = try StrategyPlanCandidateProof.canonicalJSON(Wire.change(invalid: false))
        #expect(inputs[2].contains("<untrusted source=\"strategy_plan_change\">") == candidateAdmitted)
        if candidateAdmitted {
            #expect(inputs[2].contains(candidate))
            #expect(inputs[2].contains("STRATEGY_PLAN_CHANGE_SHA256: " + digest))
            #expect(inputs[2].contains("\\u003csource\\u003e") && !inputs[2].contains("<source>"))
        }
        if [.malformedBlock, .duplicateKey, .invalidGraph, .changedBase,
            .workerOpenFence, .workerLazyQuote, .workerIndent].contains(scenario) {
            #expect(inputs[2].contains("No valid typed strategy change was admitted"))
        }
        let history = try f.plan.history(projectID: f.root)
        let proposals = history.filter { $0.action == "strategy_plan_proposed" }
        let evidence = history.filter { $0.action == "strategy_evidence_verified" }
        #expect(evidence.count == (passes ? 1 : 0))
        #expect(proposals.count == (verifiedProposal ? 1 : 0))
        #expect(!history.contains { $0.action == "strategy_plan_accepted" })
        if verifiedProposal {
            let event = try #require(proposals.first)
            #expect(event.actor == "orchestrator" && event.entityID == f.baseRevision?.id)
            let payload = try #require(event.payloadJSON)
            let object = try #require(try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
            #expect(object["verifiedCandidateDigest"] as? String == digest)
            #expect(object["workerID"] as? String == task.childSessionID && object["verifierID"] as? String == task.verifySessionID)
            #expect(!payload.contains(Wire.rawMarker))
            #expect(object["change"] != nil)
        }
        let revisions = try f.plan.revisions(projectID: f.root)
        #expect(revisions.count == 1 && revisions.first?.id == f.baseRevision?.id)
        let base = try #require(f.baseRevision)
        let nodes = try f.plan.nodes(revisionID: base.id)
        #expect(nodes.count == 1 && nodes.first?.externalKey == "N1")
        #expect(nodes.first?.status == (scenario == .changedBase ? "done" : "pending"))
        try assertReviewedPresentation(f, task: task, digest: digest, isVerified: verifiedProposal)
    }

    enum OriginalAcceptanceScenario: CaseIterable, Equatable, Sendable {
        case authorized, authorizedIdle, why, generated, queuedOrAPI, wrongClaim, revokedFinalGate, retiredAtGate, wrongDigest, changedBase
        case workerOpenFence, workerLazyQuote, workerIndent

        var source: OriginalStrategyReplanSource {
            switch self {
            case .generated: return .generated
            case .queuedOrAPI: return .queuedOrAPI
            default: return .directComposerHuman
            }
        }

        var wire: Scenario {
            switch self {
            case .wrongDigest: return .wrongDigest
            case .changedBase: return .changedBase
            case .workerOpenFence: return .workerOpenFence
            case .workerLazyQuote: return .workerLazyQuote
            case .workerIndent: return .workerIndent
            default: return .verified
            }
        }
    }

    @Test("Actual independent worker + verifier commits only under original explicit same assessment command",
          arguments: OriginalAcceptanceScenario.allCases)
    func actualOriginalAcceptance(scenario: OriginalAcceptanceScenario) async throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        let log = try #require(AppLog.scopedTestLogDestination)
        let scratch = log.deletingLastPathComponent().deletingLastPathComponent()
        let expectedDefault = scratch.appendingPathComponent("mycoder-tests/default-home").standardizedFileURL
        try #require(WebToolProtocolEmulator.resolvedPath(ProjectDatabaseManager.defaultHomeDirectory.path)
            == WebToolProtocolEmulator.resolvedPath(expectedDefault.path))
        let project = scratch.appendingPathComponent("strategy-original-accept-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: project) }
            catch { Issue.record("Owned fixture cleanup failed: \(error)") }
        }
        let f = try Fixture(project: project, withBase: true,
            explicitText: scenario != .why, originalSource: scenario.source, idleOriginal: scenario == .authorizedIdle)
        defer { f.db.disconnectForReset() }
        if scenario == .authorizedIdle {
            #expect(ExpectedTaskIntakeLogic.shouldAdmitIdleOriginalStrategy(source: .directComposerHuman, loading: false,
                plain: true, queuedEdit: false, hasAttachments: false, mode: .orchestrator, agentMode: .build, text: f.task.text))
            let idle = Self.idleSnapshot(session: f.parent, tasks: f.tasks.tasks(for: f.parent))
            let proposal = IntakeProposal(disposition: .inline, reason: "Model offered inline", targetFiles: [], gateCommit: true)
            let admitted = OrchestratorIntakeLogic.clamp(proposal, taskText: f.task.text, snapshot: idle, projectRoot: f.root)
            #expect(admitted.disposition == .parallel && admitted.parallelPrompt != nil)
        }
        let claim = try #require(f.tasks.claimAssessment(f.task, owner: f.owner))
        defer { f.tasks.finishAssessment(f.task.id, claim: claim) }
        // The real assessment lane stores this intermediate deferred/parallel image before dispatch.
        let assessing = try #require(f.tasks.task(id: f.task.id))
        let deferred = f.tasks.update(id: f.task.id, sessionID: f.parent, expected: assessing, owner: f.owner) {
            _ = ExpectedTaskStatusLogic.transition(&$0, to: .deferred)
            $0.disposition = .parallel
        }
        try #require(deferred)
        let changeBase: (@MainActor @Sendable () throws -> Void)?
        if scenario == .changedBase { changeBase = { @MainActor in try f.changeOriginalPlan() } }
        else { changeBase = nil }
        let wire = try Wire(scenario: scenario.wire, beforeFirstReply: changeBase)
        let search = SearchWire()
        let dispatcher = ExpectedTaskDispatcher(store: f.tasks)
        let assignment = OrchestratorWorkOrder.compose(f.objection, plan: nil, priorRequirements: "Preserve original plan")
        let context = try f.context(wire, search: search)
        let authorization: DirectRequestDispatch.Authorization = {
            guard let done = f.tasks.task(id: f.task.id), done.status == .done,
                  f.tasks.ownsAssessment(f.task.id, claim: claim),
                  f.tasks.isCommittedCurrent(done, owner: f.owner)
            else { throw CancellationError() }
            if scenario == .revokedFinalGate { throw CancellationError() }
            // Returning from a callback cannot substitute a retired original assessment.
            if scenario == .retiredAtGate { f.tasks.finishAssessment(f.task.id, claim: claim) }
        }
        let handle = try #require(dispatcher.enqueue(taskID: f.task.id, sessionID: f.parent,
            context: context, prompt: assignment,
            originalAssessmentClaim: scenario == .wrongClaim ? UUID() : claim,
            originalAcceptanceAuthorization: authorization))
        await handle.value
        let posts = await wire.bodies
        let queries = await search.queries
        #expect(posts.count == 4)
        #expect(queries == [Wire.firstQuery, Wire.secondQuery])
        let task = try #require(f.tasks.task(id: f.task.id))
        let verified = ![.wrongDigest, .changedBase, .workerOpenFence, .workerLazyQuote, .workerIndent].contains(scenario)
        #expect(task.status == (verified ? .done : .failed))
        let history = try f.plan.history(projectID: f.root)
        let proposals = history.filter { $0.action == "strategy_plan_proposed" }
        let accepted = history.filter { $0.action == "strategy_plan_accepted" }
        #expect(proposals.count == (verified ? 1 : 0))
        let applies = scenario == .authorized || scenario == .authorizedIdle
        #expect(accepted.count == (applies ? 1 : 0))
        let revisions = try f.plan.revisions(projectID: f.root)
        let base = try #require(f.baseRevision)
        #expect(revisions.count == (applies ? 2 : 1))
        let savedOld = try f.plan.nodes(revisionID: base.id)
        #expect(savedOld.map(\.externalKey) == ["N1"])
        #expect(savedOld.first?.status == (scenario == .changedBase ? "done" : "pending"))
        let publication = f.tasks.reviewedPlanAcceptance(for: f.parent)
        #expect(f.tasks.reviewedPlanAcceptance(for: "foreign-sibling") == nil)
        guard applies else {
            #expect(publication == nil)
            #expect(f.tasks.reviewedPlanPresentationEpoch(for: f.parent) == nil)
            return
        }
        let published = try #require(publication)
        let revision = try #require(revisions.last)
        let proposal = try #require(proposals.first)
        let event = try #require(accepted.first)
        #expect(published.receipt.proposalID == proposal.id)
        #expect(published.receipt.revisionID == revision.id && published.receipt.version == revision.version)
        #expect(f.tasks.reviewedPlanPresentationEpoch(for: f.parent) == published.epoch)
        #expect(published.owner.scope.owner == f.owner.scope.owner)
        #expect(revision.version == base.version + 1 && revision.parentRevisionID == base.id)
        let payload = try #require(event.payloadJSON)
        let encoded = try #require(try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        #expect(encoded["authorizationKind"] as? String == "original_expected_task")
        #expect(encoded["humanID"] as? String == f.task.id.uuidString)
        #expect(event.actor == "user" && event.entityID == revision.id)
        let nodes = try f.plan.nodes(revisionID: revision.id)
        let original = try #require(nodes.first { $0.externalKey == "N1" })
        let prerequisite = try #require(nodes.first { $0.externalKey == "CHECK" })
        #expect(nodes.count == 2 && original.title == "Original task" && original.status == "pending")
        #expect(prerequisite.sortOrder < original.sortOrder)
        let edges = try f.plan.edges(revisionID: revision.id)
        #expect(edges.count == 1 && edges.first?.fromNodeID == original.id && edges.first?.toNodeID == prerequisite.id)
        // No separate later confirmation user message is fabricated by the host.
        let connection = try #require(f.db.db)
        let count = try connection.scalar("SELECT count(*) FROM main.messages WHERE session_id=? AND role='user'", f.parent) as? Int64
        #expect(count == 0)
        let reviewed = try f.db.readReviewedStrategyPlanProposals(scope: f.owner.scope, expectedOwner: f.owner.persisted)
        let acceptedPlan = try #require(reviewed.acceptedPlan)
        #expect(acceptedPlan.matches(published.receipt))
        let shownOriginal = try #require(acceptedPlan.nodes.first { $0.key == "N1" })
        let shownPrerequisite = try #require(acceptedPlan.nodes.first { $0.key == "CHECK" })
        #expect(acceptedPlan.nodes.count == 2 && shownOriginal.dependsOn == ["CHECK"])
        #expect(shownPrerequisite.title == prerequisite.title && shownPrerequisite.status == prerequisite.status)
        #expect(shownOriginal.status == original.status && shownOriginal.title == original.title)
        try assertSharedAcceptedSibling(f, revision: revision)
    }

    private func assertSharedAcceptedSibling(_ f: Fixture, revision: ProjectSpecRevision) throws {
        // B is an actual separately registered saved chat in A's project, not A's receipt recipient.
        let sibling = "foreign-sibling"
        try f.db.insertSession(id: sibling, projectId: f.root, title: "Shared checklist sibling", directory: f.root,
            modelId: f.model, providerId: f.provider)
        let scope = try f.db.readOrdinaryHistoryScope(sessionID: sibling, expectedDirectory: f.root,
            expectedGeneration: f.owner.scope.storage.generation)
        let witness = try f.db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
            expectedGeneration: scope.storage.generation)
        let shared = try f.db.readSharedActiveProjectPlan(scope: scope, expectedOwner: witness)
        #expect(shared.owner == scope.owner && shared.storage == scope.storage)
        #expect(shared.revisionID == revision.id && shared.version == revision.version)
        #expect(shared.provenance == .acceptedReceiptMatched && shared.items.count == 2)
        let old = try #require(shared.items.first { $0.id == "N1" })
        let prerequisite = try #require(shared.items.first { $0.id == "CHECK" })
        #expect(old.title == "Original task" && old.status == "pending" && old.dependsOn == ["CHECK"])
        #expect(prerequisite.title == "Check source before adapting" && prerequisite.acceptanceCriteria == ["Verify source license"])
        let privateView = try f.db.readReviewedStrategyPlanProposals(scope: scope, expectedOwner: witness)
        #expect(privateView.proposals.isEmpty && privateView.acceptedPlan == nil)
        #expect(f.tasks.reviewedPlanAcceptance(for: sibling) == nil)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try f.db.readSharedActiveProjectPlan(scope: scope, expectedOwner: f.owner.persisted)
        }
        #expect(throws: StrategyPlanError.stale) {
            try f.db.readReviewedStrategyPlanProposals(scope: scope, expectedOwner: f.owner.persisted)
        }
    }

    @Test("Idle explicit admission does not intercept ordinary, Point, queued, generated, API, plan or mere question")
    func idleAdmissionOnly() {
        let command = "пересмотри и скорректируй план"
        func admits(source: OriginalStrategyReplanSource = .directComposerHuman, loading: Bool = false,
                    plain: Bool = true, queued: Bool = false, attachments: Bool = false,
                    mode: ContextMode = .orchestrator, agent: AgentMode = .build, text: String = command) -> Bool {
            ExpectedTaskIntakeLogic.shouldAdmitIdleOriginalStrategy(source: source, loading: loading,
                plain: plain, queuedEdit: queued, hasAttachments: attachments, mode: mode, agentMode: agent, text: text)
        }
        #expect(admits())
        #expect(!admits(source: .generated))
        #expect(!admits(source: .queuedOrAPI))
        #expect(!admits(loading: true))
        #expect(!admits(plain: false))
        #expect(!admits(queued: true))
        #expect(!admits(attachments: true))
        #expect(!admits(mode: .normal))
        #expect(!admits(mode: .pointContext))
        #expect(!admits(agent: .plan))
        #expect(!admits(text: "Почему не поискал готовый проект?"))
        #expect(!admits(text: "если нужно пересмотри и скорректируй план"))
        let idle = Self.idleSnapshot(session: "synthetic", tasks: [])
        let proposed = IntakeProposal(disposition: .parallel, reason: "Model offered parallel", targetFiles: [], gateCommit: true)
        let ordinary = OrchestratorIntakeLogic.clamp(proposed, taskText: "Why not reuse an existing template?",
            snapshot: idle, projectRoot: "/synthetic")
        #expect(ordinary.disposition == .inline)
        var revision = ExpectedTask(sessionID: "synthetic", text: command)
        revision.deferTrigger = .afterMainTurn
        #expect(!OrchestratorIntakeLogic.shouldExecuteNow(revision, snapshot: idle))
        var unrelated = ExpectedTask(sessionID: "synthetic", text: "Read existing files")
        unrelated.deferTrigger = .afterMainTurn
        #expect(OrchestratorIntakeLogic.shouldExecuteNow(unrelated, snapshot: idle))
    }

    private static func idleSnapshot(session: String, tasks: [ExpectedTask]) -> ChatWorkSnapshot {
        .init(sessionID: session, isLoading: false, stage: .research, filesTouchedThisTurn: [],
              pendingApprovals: [], runningSubagents: [], expectedTasks: tasks, gitDirtyFiles: [])
    }

    private func assertReviewedPresentation(_ f: Fixture, task: ExpectedTask, digest: String, isVerified: Bool) throws {
        let scope = f.owner.scope
        let history = try f.plan.history(projectID: f.root).map(\.id)
        let snapshot = try f.db.readReviewedStrategyPlanProposals(scope: scope)
        #expect(snapshot.owner == scope.owner && snapshot.storage == scope.storage)
        #expect(!snapshot.hasOlderCandidates)
        #expect(snapshot.proposals.count == (isVerified ? 1 : 0))
        #expect(try f.plan.history(projectID: f.root).map(\.id) == history)
        guard isVerified else { return }
        let proposal = try #require(snapshot.proposals.first)
        #expect(proposal.status == .currentBase && proposal.candidateDigest == digest)
        let base = try #require(f.baseRevision)
        #expect(proposal.baseRevisionID == base.id && proposal.baseVersion == base.version)
        #expect(proposal.workerID == task.childSessionID && proposal.verifierID == task.verifySessionID)
        #expect(try StrategyPlanCandidateProof.canonicalJSON(proposal.change)
            == StrategyPlanCandidateProof.canonicalJSON(Wire.change(invalid: false)))
        try assertPresentationRetirement(f, proposal: proposal)
    }

    private func assertPresentationRetirement(_ f: Fixture, proposal: ReviewedStrategyPlanProposal) throws {
        let scope = f.owner.scope
        let sibling = "synthetic-strategy-sibling"
        try f.db.insertSession(id: sibling, projectId: f.root, title: "Sibling", directory: f.root)
        let siblingScope = try f.db.readOrdinaryHistoryScope(sessionID: sibling, expectedDirectory: f.root,
            expectedGeneration: scope.storage.generation)
        #expect(try f.db.readReviewedStrategyPlanProposals(scope: siblingScope).proposals.isEmpty)
        try f.changeOriginalPlan()
        let changed = try f.db.readReviewedStrategyPlanProposals(scope: scope)
        let historical = try #require(changed.proposals.first)
        #expect(historical.id == proposal.id && historical.status == .historicalBase)
        #expect(changed.proposals.count == 1)
        _ = try f.plan.appendRevision(projectID: f.root, contentMarkdown: "New incomplete plan",
            summary: nil, source: "planner", parentRevisionID: proposal.baseRevisionID, createdAt: 102)
        let incomplete = try f.db.readReviewedStrategyPlanProposals(scope: scope)
        #expect(incomplete.proposals.count == 1 && incomplete.proposals.first?.status == .historicalBase)
        let connection = try #require(f.db.db)
        try connection.run("UPDATE main.sessions SET subagent_status='running' WHERE id=? COLLATE BINARY", proposal.verifierID)
        try connection.run("UPDATE main.sessions SET subagent_status='done' WHERE id=? COLLATE BINARY", proposal.verifierID)
        #expect(try f.db.readReviewedStrategyPlanProposals(scope: scope).proposals.isEmpty)
        #expect(try f.plan.revisions(projectID: f.root).count == 2)
        #expect(try f.plan.history(projectID: f.root).allSatisfy { $0.action != "strategy_plan_accepted" })
    }

    @Test("Exact consecutive plaintext digest footer, not indented code or an unfinished quote")
    func exactPlaintextFooter() throws {
        let digest = try StrategyPlanCandidateProof.digest(Wire.change(invalid: false))
        let digestLine = "STRATEGY_PLAN_CHANGE_SHA256: " + digest
        let footer = digestLine + "\nVERDICT: PASS"
        let allowed = [
            footer, footer.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n",
            "~~~text\nquoted example\n~~~\n\n" + footer, "> previously quoted\n\n" + footer
        ]
        for report in allowed { #expect(StrategyPlanCandidateProof.accepts(report, digest: digest)) }
        let denied = [
            "~~~text\n" + footer, "````text\n```\n" + footer,
            "\t" + footer, digestLine + "\n    VERDICT: PASS",
            digestLine + "\n\nVERDICT: PASS", footer + " ", "> quoted\n" + footer
        ]
        for report in denied { #expect(!StrategyPlanCandidateProof.accepts(report, digest: digest)) }
    }

    private static func wireText(_ body: Data) throws -> String {
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(object["messages"] as? [[String: Any]])
        return messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
    }

    private actor SearchWire {
        private(set) var queries: [String] = []
        func fetch(_ url: URL) throws -> String {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.scheme == "https", components.host == WebSearchLogic.endpointHost,
                  components.path == WebSearchLogic.endpointPath, let items = components.queryItems,
                  items.count == 1, items[0].name == "q", let query = items[0].value
            else { throw URLError(.unsupportedURL) }
            let expected = [Wire.firstQuery, Wire.secondQuery]
            guard queries.count < expected.count, expected[queries.count] == query else { throw URLError(.unsupportedURL) }
            queries.append(query)
            return """
                <div class="result"><a class="result__a" href="https://strategy-source.invalid/project">Candidate</a>
                <a class="result__snippet" href="https://strategy-source.invalid/project">License needs direct verification.</a></div>
                """
        }
    }

    private actor Wire: DirectChatTransport {
        static let firstQuery = "offline reusable html license"
        static let secondQuery = "existing offline html source verification"
        static let rawMarker = "UNTRUSTED_SOURCE_TEXT_ONLY_519"
        private let replies: [Data]
        private let beforeFirstReply: (@MainActor @Sendable () throws -> Void)?
        private(set) var bodies: [Data] = []

        static func change(invalid: Bool) -> StrategyPlanChange {
            .init(additions: [.init(key: "CHECK", title: "Check source before adapting",
                detail: "Verify license & offline <source> requirements", acceptance: ["Verify source license"],
                dependsOn: invalid ? ["N1"] : [])],
                prerequisites: [.init(pendingTask: "N1", newRequirement: "CHECK")])
        }

        init(scenario: Scenario, beforeFirstReply: (@MainActor @Sendable () throws -> Void)?) throws {
            self.beforeFirstReply = beforeFirstReply
            let change = Self.change(invalid: scenario == .invalidGraph)
            let digest = try StrategyPlanCandidateProof.digest(change)
            let canonical = try StrategyPlanCandidateProof.canonicalJSON(change)
            let report = "Comparison based on search snippets. " + Self.rawMarker + " Direct license verification is still pending."
            let block = "```strategy_plan_change\n" + canonical + "\n```"
            let typedReport: String
            switch scenario {
            case .noTypedCandidate: typedReport = report
            case .malformedBlock: typedReport = report + "\n" + block + "\n" + block
            case .workerOpenFence: typedReport = report + "\n```text\nquoted example\n" + block
            case .workerLazyQuote: typedReport = report + "\n> quoted example:\n" + block
            case .workerIndent: typedReport = "    " + block
            case .workerAfterClosedFence: typedReport = report + "\n```text\nprior example\n```\n\n" + block
            case .duplicateKey:
                typedReport = report + "\n" + block.replacingOccurrences(of: "\"key\":\"CHECK\"", with: "\"key\":\"OTHER\",\"key\":\"CHECK\"")
            default: typedReport = report + "\n" + block
            }
            let verdict: String
            switch scenario {
            case .failedVerifier: verdict = "VERDICT: FAIL: unsupported comparison"
            case .wrongDigest: verdict = "STRATEGY_PLAN_CHANGE_SHA256: " + String(repeating: "0", count: 64) + "\nVERDICT: PASS"
            case .missingDigest, .malformedBlock, .duplicateKey, .invalidGraph, .changedBase, .noTypedCandidate:
                verdict = "VERDICT: PASS"
            case .verified, .workerOpenFence, .workerLazyQuote, .workerIndent, .workerAfterClosedFence:
                verdict = "Bounded comparison only.\nSTRATEGY_PLAN_CHANGE_SHA256: " + digest + "\nVERDICT: PASS"
            case .verifiedAfterClosedFence:
                verdict = "A quoted example:\n```text\nnot the verdict\n```\n\nSTRATEGY_PLAN_CHANGE_SHA256: " + digest + "\nVERDICT: PASS"
            case .openFenceFooter:
                verdict = "Quoted report:\n```text\nSTRATEGY_PLAN_CHANGE_SHA256: " + digest + "\nVERDICT: PASS"
            case .indentedFooter:
                verdict = "    STRATEGY_PLAN_CHANGE_SHA256: " + digest + "\n    VERDICT: PASS"
            case .lazyQuotedFooter:
                verdict = "> The following is a worker quote:\nSTRATEGY_PLAN_CHANGE_SHA256: " + digest + "\nVERDICT: PASS"
            }
            let text = [try Self.tool(Self.firstQuery), typedReport, try Self.tool(Self.secondQuery), verdict]
            replies = try text.map { content in
                try JSONSerialization.data(withJSONObject: ["choices": [[
                    "message": ["role": "assistant", "content": content], "finish_reason": "stop"
                ]]] )
            }
        }

        private static func tool(_ query: String) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["name": "web_search", "args": ["query": query]])
            return "```tool\n" + String(decoding: data, as: UTF8.self) + "\n```"
        }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            guard url == "https://strategy-capture.invalid/v1/chat/completions", bodies.count < replies.count,
                  headers["Authorization"] == nil else { Issue.record("Unexpected fixture POST"); return nil }
            bodies.append(body)
            do {
                if bodies.count == 1, let beforeFirstReply { try await beforeFirstReply() }
                return (200, replies[bodies.count - 1])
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

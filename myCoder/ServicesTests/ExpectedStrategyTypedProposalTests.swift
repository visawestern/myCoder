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

        func context(_ wire: Wire, search: SearchWire) throws -> SubagentRunner.Context {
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
        let verifiedProposal = scenario == .verified || scenario == .verifiedAfterClosedFence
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
            .verifiedAfterClosedFence, .openFenceFooter, .indentedFooter, .lazyQuotedFooter
        ].contains(scenario)
        let digest = try StrategyPlanCandidateProof.digest(Wire.change(invalid: false))
        let candidate = try StrategyPlanCandidateProof.canonicalJSON(Wire.change(invalid: false))
        #expect(inputs[2].contains("<untrusted source=\"strategy_plan_change\">") == candidateAdmitted)
        if candidateAdmitted {
            #expect(inputs[2].contains(candidate))
            #expect(inputs[2].contains("STRATEGY_PLAN_CHANGE_SHA256: " + digest))
            #expect(inputs[2].contains("\\u003csource\\u003e") && !inputs[2].contains("<source>"))
        }
        if [.malformedBlock, .duplicateKey, .invalidGraph, .changedBase].contains(scenario) {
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
            case .verified: verdict = "Bounded comparison only.\nSTRATEGY_PLAN_CHANGE_SHA256: " + digest + "\nVERDICT: PASS"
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

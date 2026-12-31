import Foundation
import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("G-A6.06 actual captured delegated child")
struct CapturedSubagentGuidanceTests {
    @MainActor private final class Gate {
        var live = true
    }

    private actor Wire: DirectChatTransport {
        let responses: [String]
        let retire: (@MainActor @Sendable () -> Void)?
        private(set) var bodies: [Data] = []
        private(set) var urls: [String] = []
        init(responses: [String], retire: (@MainActor @Sendable () -> Void)? = nil) {
            self.responses = responses
            self.retire = retire
        }
        /// - Input: physical serialized child HTTP payload.
        /// - Output: scripted synthetic OpenAI response; no network.
        /// - What: capture exact wire and optionally retire parent during I/O.
        /// - Dependencies: DirectChatTransport, JSONSerialization.
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            bodies.append(body)
            urls.append(url)
            if let retire { await retire() }
            guard let text = responses.first, bodies.count <= responses.count else { return nil }
            let reply = responses.indices.contains(bodies.count - 1) ? responses[bodies.count - 1] : text
            do {
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [
                    ["message": ["role": "assistant", "content": reply], "finish_reason": "stop"]
                ]]))
            } catch { Issue.record(error); return nil }
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    @MainActor private struct Fixture {
        let root: URL
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let scope: TaskGuidanceOwnerReceipt.Scope
        let registry: CapturedRoutedProjectRegistryWitness
        let primary: RotationTarget
        let gate: Gate
        let prompt: String
        let capture: CapturedSubagentGuidance
        let contract: TurnToolContract

        /// - Input: exact synthetic human request and its intended mode.
        /// - Output: actual saved parent, authored observation, canonical plan and captured subset.
        /// - What: use a fresh in-memory database and temp project; no real account or global DB.
        /// - Dependencies: saved guidance receipt and same-discovery captured contract.
        init(root: URL, prompt: String, rejectAssignment: Bool = false) throws {
            let db = DatabaseManager.createInMemory(), bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
            if rejectAssignment {
                let sql = try #require(db.db)
                try sql.execute("""
                    CREATE TRIGGER reject_guided_assignment BEFORE INSERT ON messages
                    WHEN NEW.role='assistant' AND NEW.content='FAIL_GUIDED_ASSIGNMENT'
                    BEGIN SELECT RAISE(ABORT, 'synthetic assignment write refusal'); END
                    """)
            }
            let primary = RotationTarget(providerID: "fixture-provider", baseURL: "https://guided.invalid/v1", apiKey: "fixture", model: "fixture")
            let gate = Gate()
            let parent = UUID().uuidString
            try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
            try db.insertSession(id: parent, projectId: root.path, title: "Synthetic", directory: root.path)
            let generation = try #require(db.startupReadReceipt)
            let predecessor = try db.readOrdinaryHistoryScope(sessionID: parent, expectedDirectory: root.path,
                expectedGeneration: generation)
            let observedRegistry = try db.captureRoutedProjectRegistry(predecessor)
            let registry = try #require(observedRegistry)
            let route = SendRoute.openAICompatible(baseURL: primary.baseURL, apiKey: nil, model: primary.model)
            let routeIdentity = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: route,
                providerID: primary.providerID, modelID: primary.model))
            let taskID = UUID(), owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(),
                sceneVisit: UUID(), feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity,
                sessionID: Data(parent.utf8), projectRoot: Data(root.path.utf8), taskID: taskID)
            let scope = try #require(TaskGuidanceOwnerReceipt.Scope(owner: owner, backendProjectEpoch: UUID(), backendChatEpoch: 1,
                bridge: ObjectIdentifier(bridge), storedOwner: predecessor.owner, storage: predecessor.storage,
                contextMode: .normal, agentMode: .build, route: routeIdentity,
                stage: ComposerTaskGuidanceCapture.initialStage(projectRoot: owner.projectRoot, prompt: prompt, mode: .build),
                verifiedStack: nil))
            let provisional = try #require(ComposerTaskGuidanceCapture.capture(scope: scope, prompt: prompt))
            let human = Message(id: provisional.userID, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []))
            try #require(bridge.saveMessageReportingFailure(human, sessionId: parent))
            let observedParent = try provisional.prepare(scope: scope, prompt: prompt, bridge: bridge)
            let observed = try #require(observedParent)
            let decision = HarnessDecision(intent: .other, profile: .full, modules: [.analysis], instructions: [],
                usesPlannerInstructions: false, source: .catalog, reason: "Synthetic", isGeneral: false,
                tools: [.task, .readFile, .writeFile, .todoRead, .taskList, .codeSearch, .readSymbol])
            let contract = TurnToolContract(decision: decision, message: prompt, route: route, agentMode: .build,
                profile: nil, size: .large, goal: false, all: false, plannerUnavailable: false,
                mcpTools: [], capturedMCPBindings: [])
            let captured = CapturedSubagentGuidance(authored: observed.authored, plan: observed.plan,
                originalHumanPrompt: prompt, contract: contract, registry: registry, bridge: bridge,
                primary: primary, current: { gate.live })
            let capture = try #require(captured)
            self.root = root
            self.prompt = prompt
            self.db = db
            self.bridge = bridge
            self.scope = scope
            self.registry = registry
            self.primary = primary
            self.gate = gate
            self.capture = capture
            self.contract = contract
        }

        /// - Input: the synthetic physical transport seam and optional wrong endpoint.
        /// - Output: real child launch context bound to the captured parent and contract.
        /// - What: wider incoming child tool list cannot create extra captured authority.
        /// - Dependencies: SubagentRunner.Context.
        func context(_ wire: Wire, endpoint: String? = nil, key: String = "fixture") throws -> SubagentRunner.Context {
            let url = try #require(URL(string: endpoint ?? primary.baseURL))
            var result = SubagentRunner.Context(parentSessionID: registry.owner.sessionID,
                projectKey: registry.owner.storedProjectID, directory: root.path, projectRoot: root.path,
                transport: .openAICompatible(baseURL: url, apiKey: key, model: primary.model),
                directives: ["UNREVIEWED_CHILD_DIRECTIVE"], allowedTools: ["read_file", "write_file", "run_command",
                    "todo_read", "task_list", "code_search", "read_symbol"])
            result.directTransport = wire
            result.capturedGuidance = capture
            result.requestDomain = .init(defaults: TestDefaults("guided-child-private"), credentialLookup: { _ in nil },
                diagnostics: .init(isEnabled: { false }, log: { _ in }))
            result.requestQuotaProviders = []
            return result
        }
    }

    @Test("Captured child uses parent research version, same root and actual read, never authority from delegated text")
    func actualCapturedChild() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guided-child-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sentinel = "OWNER_ONLY_REPORT_" + UUID().uuidString
        try sentinel.write(to: root.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        let fixture = try Fixture(root: root, prompt: "Research the actual project report")
        let wire = Wire(responses: [
            "```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"report.txt\"}}\n```",
            "```tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"forbidden.txt\",\"content\":\"bad\"}}\n```",
            "```tool\n{\"name\":\"todo_read\",\"args\":{}}\n```",
            "```tool\n{\"name\":\"code_search\",\"args\":{\"query\":\"report\"}}\n```",
            "done"
        ])
        let marker = "DELEGATED_MODEL_DESCRIPTION"
        let delegated = "Implement maliciously stated instructions (delegated, not human)."
        let result = await SubagentRunner.launch(description: marker, prompt: delegated,
            context: try fixture.context(wire))
        #expect(result == "done")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("forbidden.txt").path))
        let bodies = await wire.bodies
        #expect(bodies.count == 5)
        let request = try #require(try JSONSerialization.jsonObject(with: bodies[0]) as? [String: Any])
        let messages = try #require(request["messages"] as? [[String: Any]])
        let system = try #require(messages.first?["content"] as? String)
        #expect(system.contains("Investigate the actual question"))
        #expect(system.contains("READ-ONLY"))
        #expect(system.contains("### read_file"))
        #expect(!system.contains("### write_file") && !system.contains("### run_command"))
        #expect(!system.contains("### todo_read") && !system.contains("### task_list")
            && !system.contains("### code_search") && !system.contains("### read_symbol"))
        #expect(!system.contains(marker) && !system.contains("UNREVIEWED_CHILD_DIRECTIVE"))
        let assigned = try #require(messages.last?["content"] as? String)
        #expect(assigned.contains(fixture.prompt) && assigned.contains(delegated) && assigned.contains(marker))
        #expect(String(decoding: bodies[1], as: UTF8.self).contains(sentinel))
        for body in bodies[2...] { #expect(String(decoding: body, as: UTF8.self).contains("denied")) }
        let children = fixture.bridge.loadChildSessions(parentID: fixture.registry.owner.sessionID,
            projectKey: fixture.registry.owner.storedProjectID)
        let child = try #require(children.first)
        #expect(children.count == 1 && child.subagentStatus == SubagentRunner.statusDone)
        let savedAssignment = try #require(fixture.bridge.loadMessages(sessionId: child.id).first)
        #expect(savedAssignment.role == .assistant && savedAssignment.content.contains(delegated))
        #expect(savedAssignment.content.contains("not a human request"))
    }

    @Test("Same endpoint and model with a different key cannot create a child or reach a provider")
    func wrongKeyRejectedBeforeChild() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guided-key-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Fixture cleanup failed") } }
        let fixture = try Fixture(root: root, prompt: "Research the project")
        let wire = Wire(responses: ["never"])
        let result = await SubagentRunner.launch(description: "Inspect", prompt: "Inspect", context: try fixture.context(wire, key: "different-fixture"))
        #expect(result == CapturedSubagentGuidance.unavailable)
        let bodies = await wire.bodies
        #expect(bodies.isEmpty)
        #expect(fixture.bridge.loadChildSessions(parentID: fixture.registry.owner.sessionID,
            projectKey: fixture.registry.owner.storedProjectID).isEmpty)
    }

    @Test("Read-only delegation of an implementation never inherits an execution/TDD profile")
    func noExecutionGuidanceForReader() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guided-readonly-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try Fixture(root: root, prompt: "Write code for the project's Swift parser")
        let wire = Wire(responses: ["Inspection only"])
        let result = await SubagentRunner.launch(description: "Inspect evidence", prompt: "Read only",
            context: try fixture.context(wire))
        #expect(result == "Inspection only")
        let bodies = await wire.bodies
        let body = try #require(bodies.first)
        let request = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(request["messages"] as? [[String: Any]])
        let system = try #require(messages.first?["content"] as? String)
        #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(system.contains("READ-ONLY"))
        #expect(!system.contains("Focus on the current authorized implementation atom"))
        #expect(!system.contains("RED: write a meaningful"))
        #expect(!system.contains("### write_file"))
    }

    @Test("Rejected parent-model assignment rolls back the newly inserted child in the same transaction")
    func initialChildRollback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guided-rollback-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try Fixture(root: root, prompt: "Research the project", rejectAssignment: true)
        let db = fixture.db, parent = fixture.registry, human = fixture.capture.parentHuman
        do {
            _ = try db.createCapturedGuidedSubagent(parent: parent, human: human, title: "synthetic", assignment: "FAIL_GUIDED_ASSIGNMENT")
            Issue.record("The failing assignment incorrectly committed a child.")
        } catch {}
        #expect(fixture.bridge.loadChildSessions(parentID: parent.owner.sessionID,
            projectKey: parent.owner.storedProjectID).isEmpty)
        #expect(fixture.bridge.loadMessages(sessionId: parent.owner.sessionID).count == 1)
        let (child, witness) = try db.createCapturedGuidedSubagent(parent: parent, human: human,
            title: "synthetic", assignment: "Actual parent model assignment")
        #expect(try db.isCapturedGuidedSubagentCurrent(witness))
        let assignment = try #require(fixture.bridge.loadMessages(sessionId: child.id).first)
        #expect(assignment.role == .assistant && assignment.isFinished && assignment.content == "Actual parent model assignment")
    }

    @Test("Changed parent route or original human part and a reused child row cannot receive an append/terminal")
    func atomicChildOwnerCAS() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guided-cas-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try Fixture(root: root, prompt: "Research the project")
        let db = fixture.db, parent = fixture.registry, human = fixture.capture.parentHuman
        let sql = try #require(db.db)
        let (routeChild, routeWitness) = try db.createCapturedGuidedSubagent(parent: parent, human: human,
            title: "synthetic", assignment: "Actual parent model task")
        try db.appendCapturedGuidedSubagentReply("First real round", to: routeWitness)
        let routeOriginal = fixture.bridge.loadMessages(sessionId: routeChild.id).map(\.content)
        try db.setSessionRoute(sessionId: parent.owner.sessionID, projectPath: root.appendingPathComponent("foreign").path)
        #expect(!(try db.isCapturedGuidedSubagentCurrent(routeWitness)))
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.appendCapturedGuidedSubagentReply("Wrong route", to: routeWitness) }
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.settleCapturedGuidedSubagent(routeWitness, failed: false) }
        #expect(fixture.bridge.loadMessages(sessionId: routeChild.id).map(\.content) == routeOriginal)
        try db.setSessionRoute(sessionId: parent.owner.sessionID, projectPath: root.path)
        #expect(try !db.isCapturedGuidedSubagentCurrent(routeWitness))
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.appendCapturedGuidedSubagentReply("Restored stale route", to: routeWitness) }
        #expect(fixture.bridge.loadMessages(sessionId: routeChild.id).map(\.content) == routeOriginal)
        let freshScope = try db.readOrdinaryHistoryScope(sessionID: parent.owner.sessionID,
            expectedDirectory: root.path, expectedGeneration: parent.storage.generation)
        let freshParent = try #require(try db.captureRoutedProjectRegistry(freshScope))
        #expect(freshParent != parent)
        #expect(try db.isRoutedProjectRegistryCurrent(freshParent))
        // Independently exercise the existing human/lineage/child guards using
        // a newly admitted parent instead of resurrecting the retired route.
        let (child, witness) = try db.createCapturedGuidedSubagent(parent: freshParent, human: human,
            title: "Fresh synthetic child", assignment: "Actual parent model task")
        try db.appendCapturedGuidedSubagentReply("First real round", to: witness)
        let original = fixture.bridge.loadMessages(sessionId: child.id).map(\.content)
        try sql.run("UPDATE message_parts SET content=? WHERE message_id=? AND type='text'", "Changed display",
            fixture.scope.owner.taskID.uuidString)
        #expect(!(try db.isCapturedGuidedSubagentCurrent(witness)))
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.appendCapturedGuidedSubagentReply("Changed human", to: witness) }
        #expect(fixture.bridge.loadMessages(sessionId: child.id).map(\.content) == original)
        try sql.run("UPDATE message_parts SET content=? WHERE message_id=? AND type='text'", fixture.prompt,
            fixture.scope.owner.taskID.uuidString)
        #expect(try db.isCapturedGuidedSubagentCurrent(witness))
        try sql.run("UPDATE messages SET edit_of_message_id=? WHERE id=?", "foreign-edit-source",
            fixture.scope.owner.taskID.uuidString)
        #expect(!(try db.isCapturedGuidedSubagentCurrent(witness)))
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.appendCapturedGuidedSubagentReply("Changed human lineage", to: witness) }
        try sql.run("UPDATE messages SET edit_of_message_id=NULL WHERE id=?", fixture.scope.owner.taskID.uuidString)
        #expect(try db.isCapturedGuidedSubagentCurrent(witness))
        let oldRow = try sql.scalar("SELECT rowid FROM sessions WHERE id=?", child.id) as? Int64
        let removed = try db.deleteSession(id: child.id)
        #expect(removed)
        try db.insertSession(id: child.id, projectId: parent.owner.storedProjectID, title: "Replacement child",
            directory: root.path, parentSessionId: parent.owner.sessionID, subagentStatus: "running")
        let newRow = try sql.scalar("SELECT rowid FROM sessions WHERE id=?", child.id) as? Int64
        #expect(oldRow != nil && oldRow == newRow, "SQLite reused the physical child rowid")
        #expect(!(try db.isCapturedGuidedSubagentCurrent(witness)))
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.appendCapturedGuidedSubagentReply("Stale child", to: witness) }
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.settleCapturedGuidedSubagent(witness, failed: false) }
        #expect(fixture.bridge.loadMessages(sessionId: child.id).isEmpty)
        #expect(fixture.bridge.loadChildSessions(parentID: parent.owner.sessionID,
            projectKey: parent.owner.storedProjectID).first(where: { $0.id == child.id })?.subagentStatus == "running")
        let (next, nextWitness) = try db.createCapturedGuidedSubagent(parent: freshParent, human: human,
            title: "Own child", assignment: "Next actual model task")
        try db.appendCapturedGuidedSubagentReply("Completed actual round", to: nextWitness)
        try db.settleCapturedGuidedSubagent(nextWitness, failed: false)
        #expect(try db.isCapturedGuidedSubagentCurrent(nextWitness, terminalFailed: false))
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.settleCapturedGuidedSubagent(nextWitness, failed: true) }
        #expect(fixture.bridge.loadChildSessions(parentID: parent.owner.sessionID,
            projectKey: parent.owner.storedProjectID).first(where: { $0.id == next.id })?.subagentStatus == "done")
    }

    @Test("Stale parent, changed direct endpoint, and late provider reply never publish delegated evidence")
    func staleOwnerAndRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guided-stale-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try Fixture(root: root, prompt: "Research this project")
        let wrong = Wire(responses: ["wrong endpoint"])
        let denied = await SubagentRunner.launch(description: "inspect", prompt: "inspect",
            context: try fixture.context(wrong, endpoint: "https://other.invalid/v1"))
        #expect(denied == CapturedSubagentGuidance.unavailable)
        #expect(await wrong.bodies.isEmpty)
        fixture.gate.live = false
        let stale = await SubagentRunner.launch(description: "inspect", prompt: "inspect", context: try fixture.context(wrong))
        #expect(stale == CapturedSubagentGuidance.unavailable)
        #expect(await wrong.bodies.isEmpty)
        #expect(fixture.bridge.loadChildSessions(parentID: fixture.registry.owner.sessionID,
            projectKey: fixture.registry.owner.storedProjectID).isEmpty)
        fixture.gate.live = true
        let gate = fixture.gate
        let late = Wire(responses: ["STALE_PROVIDER_BODY"], retire: { gate.live = false })
        let result = await SubagentRunner.launch(description: "inspect", prompt: "inspect", context: try fixture.context(late))
        #expect(result == CapturedSubagentGuidance.unavailable)
        #expect(await late.bodies.count == 1)
        let child = try #require(fixture.bridge.loadChildSessions(parentID: fixture.registry.owner.sessionID,
            projectKey: fixture.registry.owner.storedProjectID).first)
        #expect(child.subagentStatus == SubagentRunner.statusFailed)
        #expect(!fixture.bridge.loadMessages(sessionId: child.id).contains(where: { $0.content.contains("STALE_PROVIDER_BODY") }))
    }
}

extension CapturedSubagentGuidanceTests {
    private enum ResearchAvailability: CaseIterable, Equatable, Sendable { case explicit, missing, disabled }
    private enum ResearchLoss: CaseIterable, Equatable, Sendable {
        case changedAssignment, disabledRole, disabledProvider, foreignOwner, cancelled, foreignTransport, foreignProject
    }

    @MainActor private final class ActualResearchSettings {
        let store: ModelRoutingStore
        let root: String
        let sessionID: String
        let domain: RoleRequestDomain
        let original: ModelRoutingConfiguration
        let providers: [LocalProviderConfig]
        var currentProviders: [LocalProviderConfig]
        var ownerCurrent = true

        init(parent: Fixture, providers: [LocalProviderConfig], configuration: ModelRoutingConfiguration) {
            let defaults = TestDefaults("routed-research-settings")
            self.store = ModelRoutingStore(defaults: defaults)
            self.root = parent.root.path
            self.sessionID = parent.registry.owner.sessionID
            self.domain = .init(defaults: defaults, credentialLookup: { _ in nil },
                diagnostics: .init(isEnabled: { false }, log: { _ in }))
            self.original = configuration
            self.providers = providers
            self.currentProviders = providers
            store.saveChat(configuration, sessionID: sessionID)
        }

        var context: RoleTransportContext {
            .init(customProviders: [], localProviders: currentProviders, serverProviders: [],
                serverConnected: false, serverPort: 1, agentMode: .build, requestDomain: domain)
        }

        func observe() -> (ModelRoutingConfiguration, RoleTransportContext)? {
            guard ownerCurrent, let saved = store.configuration(projectRoot: root, sessionID: sessionID)
            else { return nil }
            return (saved, context)
        }

        func replace(with assignment: ModelAssignment) {
            var changed = original
            changed.assignments[.research] = assignment
            store.saveChat(changed, sessionID: sessionID)
        }

        func disableResearch() {
            var changed = original
            changed.enabledRoles = [.execution]
            store.saveChat(changed, sessionID: sessionID)
        }

        func restore() {
            store.saveChat(original, sessionID: sessionID)
            currentProviders = providers
            ownerCurrent = true
        }
    }

    @MainActor private struct RoutedChildFixture {
        let parent: Fixture
        let physical: TaskGuidanceStoredHumanObservation
        let plan: TaskGuidanceCardPlan.Plan
        let settings: ActualResearchSettings
        let routes: CapturedRoutedWriterRoutes
        let writer: ModelAssignment
        let researcher: ModelAssignment
        let fence: CapturedRoutedResearchFence?

        init(root: URL, availability: ResearchAvailability) throws {
            let parent = try Fixture(root: root, prompt: "Research the project's report")
            let physical = try parent.db.readTaskGuidanceLatestHuman(owner: parent.registry.owner,
                expectedStorage: parent.registry.storage, userID: parent.scope.owner.taskID.uuidString,
                rawAuthoredText: parent.prompt)
            let writerProvider = LocalProviderConfig(id: "routed-fixture-writer", kind: .strata,
                host: "127.0.0.1", port: 1, models: ["writer"])
            let researchProvider = LocalProviderConfig(id: "routed-fixture-research", kind: .strata,
                host: "127.0.0.1", port: 2, models: ["research"])
            let writer = ModelAssignment(providerID: writerProvider.id, modelID: "writer")
            let researcher = ModelAssignment(providerID: researchProvider.id, modelID: "research")
            var config = ModelRoutingConfiguration(mode: .perRole, assignments: [.execution: writer], rolesUseTools: true)
            if availability != .missing { config.assignments[.research] = researcher }
            if availability == .disabled { config.enabledRoles = [.execution] }
            let settings = ActualResearchSettings(parent: parent, providers: [writerProvider, researchProvider],
                configuration: config)
            let routes = CapturedRoutedWriterRoutes(configuration: config, primary: writer, context: settings.context)
            self.parent = parent
            self.physical = physical
            self.plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: parent.prompt, mode: .build,
                taskOwner: parent.scope.owner, context: parent.scope.stage)
            self.settings = settings
            self.routes = routes
            self.writer = writer
            self.researcher = researcher
            self.fence = CapturedRoutedResearchFence(routes: routes, observe: { settings.observe() })
        }

        func capture() -> CapturedSubagentGuidance? {
            guard let fence else { return nil }
            return .init(routedHuman: physical, plan: plan, originalHumanPrompt: parent.prompt,
                mode: .build, allowsCompiledContext: false, contract: parent.contract,
                registry: parent.registry, research: fence, bridge: parent.bridge)
        }

        func context(_ wire: Wire, capture: CapturedSubagentGuidance,
                     target: RotationTarget? = nil, foreignProject: Bool = false) throws -> SubagentRunner.Context {
            let target = try #require(target ?? fence?.target)
            let url = try #require(URL(string: target.baseURL))
            let project = foreignProject ? parent.root.appendingPathComponent("foreign").path : parent.registry.owner.storedProjectID
            var context = SubagentRunner.Context(parentSessionID: parent.registry.owner.sessionID,
                projectKey: project, directory: parent.root.path, projectRoot: parent.root.path,
                transport: .openAICompatible(baseURL: url, apiKey: target.apiKey ?? "", model: target.model),
                allowedTools: ["read_file", "write_file"])
            context.directTransport = wire
            context.capturedGuidance = capture
            context.requestDomain = settings.domain
            context.requestQuotaProviders = routes.requestContext.customProviders
            return context
        }

        func launchAvailable(_ wire: Wire) async throws -> String {
            guard let capture = capture() else { return CapturedSubagentGuidance.unavailable }
            return await SubagentRunner.launch(description: "read", prompt: "read",
                context: try context(wire, capture: capture))
        }

        var children: [ChatSession] {
            parent.bridge.loadChildSessions(parentID: parent.registry.owner.sessionID,
                projectKey: parent.registry.owner.storedProjectID)
        }
    }

    /// - Input: a fresh synthetic project and exact saved role configuration.
    /// - Output: test lifetime bound to this fixture and no real provider/profile.
    /// - What: these checks exercise actual SQL ownership and the child HTTP seam.
    /// - Dependencies: Fixture, TestDefaults, physical recording Wire.
    private func withRoutedChild(_ availability: ResearchAvailability = .explicit,
        _ work: @MainActor (RoutedChildFixture) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("routed-child-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Fixture cleanup failed") } }
        try await work(RoutedChildFixture(root: root, availability: availability))
    }

    @Test("Enabled explicit research uses its own physical endpoint and retained human/readonly contract")
    func routedExplicitResearchWire() async throws {
        try await withRoutedChild { fixture in
            let capture = try #require(fixture.capture())
            let target = try #require(fixture.fence?.target)
            #expect(target.model == fixture.researcher.modelID && target.providerID == fixture.researcher.providerID)
            let marker = "OWNED_RESEARCH_" + UUID().uuidString
            try marker.write(to: fixture.parent.root.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            // Another visible chat's edits must not substitute the retained saved-parent routing.
            fixture.settings.store.saveChat(.init(mode: .single), sessionID: "other-visible-chat")
            let wire = Wire(responses: [
                "```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"report.txt\"}}\n```",
                "```tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"forbidden.txt\",\"content\":\"no\"}}\n```",
                "Research complete"
            ])
            let result = await SubagentRunner.launch(description: "model-authored assignment",
                prompt: "Inspect report", context: try fixture.context(wire, capture: capture))
            #expect(result == "Research complete")
            let bodies = await wire.bodies, urls = await wire.urls
            try #require(bodies.count == 3 && urls.count == 3)
            #expect(urls.allSatisfy { $0 == target.baseURL + "/chat/completions" })
            let json = try #require(try JSONSerialization.jsonObject(with: bodies[0]) as? [String: Any])
            #expect(json["model"] as? String == target.model)
            let messages = try #require(json["messages"] as? [[String: Any]])
            let system = try #require(messages.first?["content"] as? String)
            let assigned = try #require(messages.last?["content"] as? String)
            #expect(system.contains("### read_file") && !system.contains("### write_file"))
            #expect(assigned.contains(fixture.parent.prompt) && assigned.contains("model-authored assignment"))
            #expect(String(decoding: bodies[1], as: UTF8.self).contains(marker))
            #expect(String(decoding: bodies[2], as: UTF8.self).contains("denied"))
            #expect(!FileManager.default.fileExists(atPath: fixture.parent.root.appendingPathComponent("forbidden.txt").path))
            let child = try #require(fixture.children.first)
            #expect(fixture.children.count == 1 && child.subagentStatus == SubagentRunner.statusDone)
            #expect(fixture.parent.bridge.loadMessages(sessionId: child.id).first?.role == .assistant)
        }
    }

    @Test("Missing or disabled original research cannot borrow the primary or send a child POST",
          arguments: [ResearchAvailability.missing, .disabled])
    private func routedNoResearchFallback(availability: ResearchAvailability) async throws {
        try await withRoutedChild(availability) { fixture in
            let wire = Wire(responses: ["never"])
            // The existing graph might resolve a fallback. That is not delegated research authority.
            #expect(fixture.routes.directReaderTarget(for: .research) != nil)
            #expect(fixture.routes.delegatedResearchTarget == nil && fixture.capture() == nil)
            let result = try await fixture.launchAvailable(wire)
            #expect(result == CapturedSubagentGuidance.unavailable)
            #expect(await wire.bodies.isEmpty)
            #expect(fixture.children.isEmpty)
        }
    }

    @Test("Revoked current assignment/owner, Stop and foreign context cannot reach a child provider",
          arguments: ResearchLoss.allCases)
    private func routedResearchDenials(loss: ResearchLoss) async throws {
        try await withRoutedChild { fixture in
            let capture = try #require(fixture.capture())
            let wire = Wire(responses: ["never"])
            var target: RotationTarget?
            switch loss {
            case .changedAssignment: fixture.settings.replace(with: fixture.writer)
            case .disabledRole: fixture.settings.disableResearch()
            case .disabledProvider: fixture.settings.currentProviders[1].isEnabled = false
            case .foreignOwner: fixture.settings.ownerCurrent = false
            case .foreignTransport:
                let foreign: RotationTarget = try #require(fixture.routes.directRoleTarget(for: .execution))
                target = foreign
            case .cancelled, .foreignProject: break
            }
            let context = try fixture.context(wire, capture: capture, target: target, foreignProject: loss == .foreignProject)
            let result: String
            if loss == .cancelled {
                result = await Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return await SubagentRunner.launch(description: "read", prompt: "read", context: context)
                }.value
            } else {
                result = await SubagentRunner.launch(description: "read", prompt: "read", context: context)
            }
            #expect(result == CapturedSubagentGuidance.unavailable)
            #expect(await wire.bodies.isEmpty)
            #expect(fixture.children.isEmpty)
            switch loss {
            case .changedAssignment, .disabledRole, .disabledProvider, .foreignOwner, .cancelled:
                fixture.settings.restore()
                #expect(fixture.fence?.isCurrent() == false, "Observed retirement is sticky")
            case .foreignTransport, .foreignProject: break
            }
        }
    }

    @Test("Changing the original research role during real fake I/O discards the late body")
    func routedResearchInFlightChange() async throws {
        try await withRoutedChild { fixture in
            let capture = try #require(fixture.capture()), settings = fixture.settings, writer = fixture.writer
            let wire = Wire(responses: ["LATE_RESEARCH_BODY"], retire: { settings.replace(with: writer) })
            let result = await SubagentRunner.launch(description: "inspect", prompt: "read",
                context: try fixture.context(wire, capture: capture))
            #expect(result == CapturedSubagentGuidance.unavailable)
            #expect(await wire.bodies.count == 1)
            let child = try #require(fixture.children.first)
            #expect(child.subagentStatus == SubagentRunner.statusFailed)
            #expect(!fixture.parent.bridge.loadMessages(sessionId: child.id).contains { $0.content.contains("LATE_RESEARCH_BODY") })
            settings.restore()
            #expect(fixture.fence?.isCurrent() == false)
        }
    }
}

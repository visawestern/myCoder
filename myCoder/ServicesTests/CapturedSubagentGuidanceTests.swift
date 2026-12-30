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
        let (child, witness) = try db.createCapturedGuidedSubagent(parent: parent, human: human,
            title: "synthetic", assignment: "Actual parent model task")
        try db.appendCapturedGuidedSubagentReply("First real round", to: witness)
        let original = fixture.bridge.loadMessages(sessionId: child.id).map(\.content)
        try db.setSessionRoute(sessionId: parent.owner.sessionID, projectPath: root.appendingPathComponent("foreign").path)
        #expect(!(try db.isCapturedGuidedSubagentCurrent(witness)))
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.appendCapturedGuidedSubagentReply("Wrong route", to: witness) }
        #expect(throws: OrdinaryStoredHistoryReadError.self) { try db.settleCapturedGuidedSubagent(witness, failed: false) }
        #expect(fixture.bridge.loadMessages(sessionId: child.id).map(\.content) == original)
        try db.setSessionRoute(sessionId: parent.owner.sessionID, projectPath: root.path)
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
            projectKey: parent.owner.storedProjectID).first?.subagentStatus == "running")
        let (next, nextWitness) = try db.createCapturedGuidedSubagent(parent: parent, human: human,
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

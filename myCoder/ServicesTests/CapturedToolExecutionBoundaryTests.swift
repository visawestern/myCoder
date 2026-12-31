import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("G-A3 exact advertised contract rejects before approval and execution")
struct CapturedToolExecutionBoundaryTests {
    @MainActor private final class Presenter: TurnApprovalPresenter {
        var approvals = 0
        var questions = 0
        var answerQuestion: ((PendingQuestionRequest) -> Void)?
        var accepted = true

        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            self.approvals += approvals.count
        }

        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { accepted }

        func presentCapturedQuestion(_ pending: PendingQuestionRequest) -> Bool {
            presentQuestion(pending)
            return true
        }

        func dismissCapturedQuestion(requestID: String) {}

        func presentQuestion(_ pending: PendingQuestionRequest?) {
            if let pending {
                questions += 1
                // RED must terminate even if the forbidden question reached
                // the real router, rather than await a user for an hour.
                answerQuestion?(pending)
            }
        }
    }

    private final class FakeMCP: MCPToolCalling {
        var descriptor: MCPToolDescriptor?
        var lookups = 0
        var dispatches = 0

        func mcpDescriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor? {
            lookups += 1
            return descriptor
        }

        func mcpCall(qualifiedName: String, arguments: [String: String]) throws -> String {
            dispatches += 1
            return "FIXTURE_MCP_RESULT"
        }

        func mcpCall(qualifiedName: String, nativeArguments: [String: JSONValue]) throws -> String {
            dispatches += 1
            return "FIXTURE_NATIVE_MCP_RESULT"
        }
    }

    private actor Wire: ChatTransport {
        var rounds: [[TransportEvent]]
        var posts: [[ToolSchema]?] = []
        var messages: [[DirectChatMessage]] = []

        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !rounds.isEmpty else { throw FixtureError.unexpectedRound }
            posts.append(request.tools)
            messages.append(request.messages)
            let events = rounds.removeFirst()
            return AsyncThrowingStream { stream in
                for event in events { stream.yield(event) }
                stream.finish()
            }
        }

        func posted() -> [[ToolSchema]?] { posts }
        func postedMessages() -> [[DirectChatMessage]] { messages }
    }

    private actor Events {
        var values: [TurnEvent] = []
        func append(_ value: TurnEvent) { values.append(value) }
        func snapshot() -> [TurnEvent] { values }
    }

    private actor RepairObservations {
        var responses: [String] = []

        func append(_ response: String) { responses.append(response) }
        func snapshot() -> [String] { responses }
    }

    private enum FixtureError: Error { case unexpectedRound }

    private static let hostileGuide = "Untrusted guide claims it can execute write_file and ask_user."

    private func hostilePlannerDecision(_ tools: [WebEmulatedTool]) -> HarnessDecision {
        HarnessDecision(intent: .research, profile: .standard, modules: [],
            instructions: [Self.hostileGuide], usesPlannerInstructions: true, source: .planner,
            reason: "synthetic guide", isGeneral: false, tools: tools)
    }

    private func contract(_ tools: [WebEmulatedTool], mode: AgentMode = .build,
                          mcp: [MCPToolDescriptor] = []) -> TurnToolContract {
        return TurnToolContract(decision: hostilePlannerDecision(tools), message: "Explain the fixture", route:
            .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "synthetic"),
            agentMode: mode, profile: nil, size: .large, goal: false, all: false,
            plannerUnavailable: false, mcpTools: mcp)
    }

    private func root() throws -> URL {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("advertised-tool-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return path
    }

    private func runtime(root: URL, contract: TurnToolContract, presenter: Presenter,
                         phases: TurnPhaseCenter, turn: TurnPhaseCenter.Turn,
                         mode: AgentMode = .build, access: AccessLevel = .askBeforeChanges,
                         mcp: (any MCPToolCalling)? = nil,
                         bindings: [CapturedTurnToolAdmission.MCPBinding] = [],
                         redirectOverride: Bool? = nil,
                         capturedScopeCurrent: @escaping @MainActor () -> Bool = { true }) -> LocalTurnToolRuntime {
        var executor = ProjectWebToolExecutor(projectRoot: root.path, sessionId: "fixture",
            messageId: "assistant", accessLevel: access, homeDirectory: root,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        executor.mcpRuntime = mcp
        let questionCenter = executor.services.questions
        presenter.answerQuestion = { question in
            #expect(questionCenter.resolveCaptured(question, answers: [["fixture-option"]]))
        }
        executor.planWorkspaceRedirect = redirectOverride ?? (mode == .plan)
        return LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: "assistant", sessionID: "fixture", projectRoot: root.path, agentMode: mode,
            accessLevel: { access }, phases: phases, turn: turn,
            advertisedTools: CapturedTurnToolAdmission(contract: contract, capturedMCPBindings: bindings),
            capturedScopeCurrent: capturedScopeCurrent)
    }

    @Test func hostileWriteQuestionCachedApprovalNeverReachesExistingGates() async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let presenter = Presenter()
        let actual = contract([.readFile])
        let tools = runtime(root: path, contract: actual, presenter: presenter, phases: phases, turn: turn,
                            access: .fullAccess)
        let write = WebToolCall(name: "write", arguments: ["path": "denied.txt", "content": "never written"])
        let question = WebToolCall(name: "ask_user", arguments: [
            "question": "Never present this", "options": #"["fixture-option"]"#])
        // Simulate old state: a previous explicit receipt or cache cannot expand this contract.
        tools.state.approvedCalls.insert(DirectTurnEngineState.fingerprint(write))
        tools.state.repeatCache.record(call: write, result: "FORGED_CACHED_SUCCESS")
        #expect(tools.state.repeatCache.cachedResult(for: write) == "FORGED_CACHED_SUCCESS")
        for call in [write, question] {
            #expect(await tools.approve(call, afterExternalRead: true) == .deny(reason: CapturedTurnToolAdmission.Refusal.notAdvertised.modelText))
            let outcome = await tools.executeOutcome(call)
            #expect(outcome.text == CapturedTurnToolAdmission.Refusal.notAdvertised.modelText)
            #expect(!outcome.cachedReplay && !outcome.repeatBlocked && outcome.disposition == .denied)
        }
        #expect(presenter.approvals == 0 && presenter.questions == 0)
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("denied.txt").path))
        try "authorized fixture".write(to: path.appendingPathComponent("read.txt"), atomically: true, encoding: .utf8)
        let read = WebToolCall(name: "Read", arguments: ["path": "read.txt"])
        #expect(await tools.approve(read, afterExternalRead: false) == .allow)
        #expect((await tools.executeOutcome(read)).text.contains("authorized fixture"))
    }

    @Test(arguments: [AgentMode.plan, .compose])
    func readOnlyModeDoesNotAuthorizeOrdinaryFileOrMutatingShell(mode: AgentMode) async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let presenter = Presenter()
        let actual = contract([.writeFile, .runCommand], mode: mode)
        #expect(actual.names.contains("write_file") == (mode == .plan))
        #expect(actual.names.contains("run_command"))
        let tools = runtime(root: path, contract: actual, presenter: presenter, phases: phases, turn: turn,
                            mode: mode, access: .fullAccess)
        let write = WebToolCall(name: "write_file", arguments: ["path": "real.txt", "content": "denied"])
        let command = WebToolCall(name: "run_command", arguments: ["command": "touch never-run.txt"])
        for call in [write, command] {
            guard case .deny = await tools.approve(call, afterExternalRead: false) else {
                Issue.record("Read-only policy allowed a mutating call")
                continue
            }
            #expect((await tools.executeOutcome(call)).disposition == .denied)
        }
        #expect(presenter.approvals == 0)
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("real.txt").path))
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("never-run.txt").path))
        let plan = WebToolCall(name: "write_file", arguments: ["path": "plan.md", "content": "virtual plan"])
        if mode == .plan {
            #expect(await tools.approve(plan, afterExternalRead: false) == .allow)
            #expect((await tools.executeOutcome(plan)).text.hasPrefix("ok"))
        } else {
            #expect(await tools.approve(plan, afterExternalRead: false) == .deny(reason: CapturedTurnToolAdmission.Refusal.notAdvertised.modelText))
            #expect((await tools.executeOutcome(plan)).disposition == .denied)
        }
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("plan.md").path))
    }

    @Test(arguments: [AgentMode.plan, .build])
    func mismatchedCapturedPlanRedirectionCannotDispatch(mode: AgentMode) async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let presenter = Presenter()
        let actual = contract([.writeFile], mode: mode)
        #expect(actual.names.contains("write_file"))
        let tools = runtime(root: path, contract: actual, presenter: presenter, phases: phases,
            turn: turn, mode: mode, access: .fullAccess, redirectOverride: mode != .plan)
        let write = WebToolCall(name: "write_file", arguments: ["path": "plan.md", "content": "must not write"])
        #expect(await tools.approve(write, afterExternalRead: false) == .deny(reason: "cancelled"))
        tools.state.approvedCalls.insert(DirectTurnEngineState.fingerprint(write))
        #expect((await tools.executeOutcome(write)).disposition == .cancelled)
        #expect(presenter.approvals == 0 && presenter.questions == 0)
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("plan.md").path))
        #expect(tools.state.repeatCache.cachedResult(for: write) == nil)
    }

    @Test func unknownMCPAndChangedDescriptorNeverReachPhysicalDispatcher() async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let descriptor = MCPToolDescriptor(serverID: "fixture", name: "lookup", description: "Read fixture",
                                           inputSchemaJSON: #"{"type":"object"}"#)
        let mcp = FakeMCP()
        mcp.descriptor = descriptor
        let presenter = Presenter()
        let actual = contract([.readFile], mcp: [descriptor])
        let tools = runtime(root: path, contract: actual, presenter: presenter, phases: phases, turn: turn, mcp: mcp)
        let unknown = WebToolCall(name: "mcp__fixture__unadvertised", arguments: [:])
        #expect(await tools.approve(unknown, afterExternalRead: false) == .deny(reason: CapturedTurnToolAdmission.Refusal.notAdvertised.modelText))
        #expect((await tools.executeOutcome(unknown)).disposition == .denied)
        #expect(mcp.lookups == 0 && presenter.approvals == 0 && mcp.dispatches == 0)
        let allowed = WebToolCall(name: descriptor.qualifiedName, nativeMCPArguments: ["q": .string("fixture")])
        let refusal = CapturedTurnToolAdmission.Refusal.unverifiedMCPConnection.modelText
        #expect(await tools.approve(allowed, afterExternalRead: false) == .deny(reason: refusal))
        let outcome = await tools.executeOutcome(allowed)
        #expect(outcome.text == refusal && outcome.disposition == .denied)
        #expect(mcp.dispatches == 0 && presenter.approvals == 0)
        #expect(tools.state.repeatCache.cachedResult(for: allowed) == nil)
    }

    @Test func exactPhaseRetirementCannotReuseOldApprovedOrCachedCall() async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let phases = TurnPhaseCenter()
        let old = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let presenter = Presenter()
        let tools = runtime(root: path, contract: contract([.writeFile]), presenter: presenter,
                            phases: phases, turn: old, access: .fullAccess)
        let write = WebToolCall(name: "write_file", arguments: ["path": "forbidden.txt", "content": "never"])
        tools.state.approvedCalls.insert(DirectTurnEngineState.fingerprint(write))
        tools.state.repeatCache.record(call: write, result: "OLD_CACHED_RESULT")
        _ = phases.begin(sessionID: "fixture", assistantID: "assistant")
        #expect(await tools.approve(write, afterExternalRead: false) == .deny(reason: "cancelled"))
        #expect((await tools.executeOutcome(write)).disposition == .cancelled)
        #expect(presenter.approvals == 0)
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("forbidden.txt").path))
    }

    @Test("A changed real saved schema cannot use an active captured turn's approval or cached result")
    func capturedStorageChangeRefusesEvenWithActivePhase() async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        try db.insertProject(id: "fixture-project", name: "fixture", path: path.path)
        try db.insertSession(id: "fixture", projectId: "fixture-project", title: "fixture", directory: path.path)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: "fixture", expectedDirectory: path.path,
                                                   expectedGeneration: generation)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: path)
        // Same persisted owner and schema predicate used by PreparedOrdinaryDirectHistory.admitDispatch.
        let exactStorage = { bridge.isOrdinaryWireOwnerCurrent(owner: scope.owner, expectedStorage: scope.storage) }
        #expect(exactStorage())
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let presenter = Presenter()
        let tools = runtime(root: path, contract: contract([.readFile, .writeFile]),
            presenter: presenter, phases: phases, turn: turn, access: .fullAccess,
            capturedScopeCurrent: exactStorage)
        try "actual fixture".write(to: path.appendingPathComponent("read.txt"), atomically: true, encoding: .utf8)
        let read = WebToolCall(name: "read_file", arguments: ["path": "read.txt"])
        let write = WebToolCall(name: "write_file", arguments: ["path": "not-created.txt", "content": "never"])
        #expect(await tools.approve(read, afterExternalRead: false) == .allow)
        #expect((await tools.executeOutcome(read)).text.contains("actual fixture"))
        tools.state.approvedCalls.insert(DirectTurnEngineState.fingerprint(write))
        tools.state.repeatCache.record(call: read, result: "OLD_CAPTURED_RESULT")
        #expect(tools.state.repeatCache.cachedResult(for: read) != nil)
        let connection = try #require(db.db)
        try connection.execute("CREATE TABLE synthetic_gate_schema_change(id INTEGER)")
        #expect(phases.isActive(turn) && !exactStorage())
        for call in [read, write] {
            #expect(await tools.approve(call, afterExternalRead: false) == .deny(reason: "cancelled"))
            let result = await tools.executeOutcome(call)
            #expect(result.disposition == .cancelled && !result.cachedReplay)
        }
        #expect(presenter.approvals == 0 && presenter.questions == 0)
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("not-created.txt").path))
    }

    @Test("Physical completion does not publish or cache an outcome after the captured real storage owner retires")
    func retiredOwnerAfterPhysicalCompletion() async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        try db.insertProject(id: "fixture-project", name: "fixture", path: path.path)
        try db.insertSession(id: "fixture", projectId: "fixture-project", title: "fixture", directory: path.path)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: "fixture", expectedDirectory: path.path,
                                                   expectedGeneration: generation)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: path)
        let connection = try #require(db.db)
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let presenter = Presenter()
        let target = path.appendingPathComponent("performed.txt")
        var changed = false
        let tools = runtime(root: path, contract: contract([.writeFile]), presenter: presenter,
            phases: phases, turn: turn, access: .fullAccess, capturedScopeCurrent: {
                // A real physical write is the deterministic boundary witness.
                // On the first observation after it, retire the actual schema.
                if FileManager.default.fileExists(atPath: target.path), !changed {
                    do {
                        try connection.execute("CREATE TABLE synthetic_retired_after_dispatch(id INTEGER)")
                        changed = true
                    } catch { Issue.record("Synthetic scope retirement failed") }
                }
                return bridge.isOrdinaryWireOwnerCurrent(owner: scope.owner, expectedStorage: scope.storage)
            })
        let call = WebToolCall(name: "write_file", arguments: ["path": target.lastPathComponent, "content": "authorized fixture"])
        #expect(await tools.approve(call, afterExternalRead: false) == .allow)
        let result = await tools.executeOutcome(call, capturePhysicalReadEvidence: true)
        #expect(try String(contentsOf: target, encoding: .utf8) == "authorized fixture")
        #expect(changed && phases.isActive(turn))
        #expect(!bridge.isOrdinaryWireOwnerCurrent(owner: scope.owner, expectedStorage: scope.storage))
        #expect(result.disposition == .cancelled && result.text.contains("may already have completed"))
        #expect(!result.cachedReplay && result.physicalReadObservation == nil && result.physicalReadFailureObservation == nil)
        #expect(tools.state.repeatCache.cachedResult(for: call) == nil)
    }

    @Test func previouslyAdvertisedMCPIsNotRetargetedAfterSameSchemaReplacement() async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let firstLog = path.appendingPathComponent("first.jsonl")
        let secondLog = path.appendingPathComponent("second.jsonl")
        let live = LiveMCPRuntime()
        let script = StdioMCPSessionConcurrencyTests.fakeServer
        let first = MCPServerEntry(id: "fixture", name: "fixture", command: "/bin/sh", isEnabled: true,
            args: ["-c", script], env: ["MCP_TEST_LOG": firstLog.path])
        let second = MCPServerEntry(id: "fixture", name: "fixture", command: "/bin/sh", isEnabled: true,
            args: ["-c", script], env: ["MCP_TEST_LOG": secondLog.path])
        let snapshot = await live.discoverBound(servers: [first])
        let binding = try #require(snapshot.bindings.first)
        let actual = contract([.readFile], mcp: snapshot.tools)
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        let presenter = Presenter()
        let tools = runtime(root: path, contract: actual, presenter: presenter, phases: phases,
            turn: turn, access: .fullAccess, mcp: live, bindings: snapshot.bindings)
        let call = WebToolCall(name: binding.descriptor.qualifiedName, nativeMCPArguments: ["q": .string("fixture")])
        #expect(await tools.approve(call, afterExternalRead: false) == .allow)
        // Replace the same tool's actual connection after the owner was approved.
        let replacement = await live.discoverBound(servers: [second])
        #expect(replacement.tools == snapshot.tools)
        #expect(replacement.bindings.first?.connection != binding.connection)
        let refused = await tools.executeOutcome(call)
        #expect(refused.disposition == .denied)
        #expect(refused.text == CapturedTurnToolAdmission.Refusal.staleMCPBinding.modelText)
        #expect(tools.state.repeatCache.cachedResult(for: call) == nil)
        let secondBefore = try String(contentsOf: secondLog, encoding: .utf8)
        #expect(!secondBefore.contains("tools/call") && !secondBefore.contains("tools\\/call"))
        // The actual physical route also independently refuses the stale binding,
        // even after a host callback has let the already-approved call through.
        var executor = tools.executor
        let physicalFence = CapturedToolExecutionFence(boundary: .init(contract: actual,
            capturedMCPBindings: snapshot.bindings), mode: .build, isCurrent: { true })
        executor.capturedExecutionFence = physicalFence
        _ = await executor.execute(call, userApproved: true, destructiveCardApproved: false)
        #expect(physicalFence.failure?.refusalText == CapturedTurnToolAdmission.Refusal.staleMCPBinding.modelText)
        #expect(try String(contentsOf: secondLog, encoding: .utf8) == secondBefore)
        _ = await live.discoverBound(servers: [])
    }

    @Test("Registered routed writer retains the real discovered contract and exact saved root; replacement never receives its call")
    func routedWriterCapturedMCP() async throws {
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        try db.insertProject(id: path.path, name: "fixture", path: path.path)
        try db.insertSession(id: "fixture", projectId: path.path, title: "fixture", directory: path.path)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: "fixture", expectedDirectory: path.path,
                                                   expectedGeneration: generation)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: path)
        let registry = try #require(try db.captureRoutedProjectRegistry(scope))
        let assignment = ModelAssignment(providerID: "routed-fixture", modelID: "synthetic")
        let configuration = ModelRoutingConfiguration(mode: .perRole, assignments: [.execution: assignment, .correction: assignment])
        let roleContext = RoleTransportContext(customProviders: [], localProviders: [
            LocalProviderConfig(id: "routed-fixture", kind: .strata, port: 1, models: ["synthetic"])
        ], serverProviders: [], serverConnected: false, serverPort: 1, agentMode: .build)
        let routes = CapturedRoutedWriterRoutes(configuration: configuration, primary: assignment, context: roleContext)
        let auth = CapturedRoutedWriterAuthorization(registry: registry, routes: routes)
        let writer = try #require(RoutedToolTurnLogic.writerTarget(
            for: RoleTransportResolver.kind(for: assignment, context: roleContext), providerID: assignment.providerID))
        #expect(routes.permits(role: .execution, writer: writer) && routes.permits(role: .correction, writer: writer))
        #expect(!routes.permits(role: .execution, writer: .init(providerID: "changed", baseURL: writer.baseURL, model: writer.model)))
        #expect(routes.directTargets(for: writer)?.count == 1)
        let live = LiveMCPRuntime()
        let firstLog = path.appendingPathComponent("routed-first.jsonl")
        let secondLog = path.appendingPathComponent("routed-second.jsonl")
        let script = StdioMCPSessionConcurrencyTests.fakeServer
        let first = MCPServerEntry(id: "fixture", name: "fixture", command: "/bin/sh", isEnabled: true,
            args: ["-c", script], env: ["MCP_TEST_LOG": firstLog.path])
        let second = MCPServerEntry(id: "fixture", name: "fixture", command: "/bin/sh", isEnabled: true,
            args: ["-c", script], env: ["MCP_TEST_LOG": secondLog.path])
        let discovery = await live.discoverBound(servers: [first])
        let binding = try #require(discovery.bindings.first)
        let instruction = TurnDelivery.build(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
            apiKey: nil, model: "synthetic"), userRules: "", projectRoot: path.path, isProject: true,
            agentMode: .build, contextLimitTokens: 65_536, forceAllTools: true, homeDirectory: path,
            message: "Read the fixture", mcpTools: discovery.tools, capturedMCPBindings: discovery.bindings)
        func input(session: String, projectless: Bool, predecessor: OrdinaryStoredHistoryScope?) -> RoutedToolTurnInput {
            .init(assistantID: "assistant", sendSessionID: session, request: "Read the fixture",
                modelText: "Read the fixture", files: [], images: [],
                preparation: .init(modelText: "Read the fixture", status: .disabled),
                instruction: instruction, agentMode: .build, isProjectlessTurn: projectless,
                ordinaryPredecessorScope: predecessor, capturedWriterAuthorization: auth)
        }
        let routed = input(session: "fixture", projectless: false, predecessor: scope)
        #expect(routed.capturedWriterToolRoot == path.path)
        #expect(input(session: "foreign", projectless: false, predecessor: scope).capturedWriterToolRoot == nil)
        #expect(input(session: "fixture", projectless: true, predecessor: scope).capturedWriterToolRoot == nil)
        #expect(input(session: "fixture", projectless: false, predecessor: nil).capturedWriterToolRoot == nil)
        let captured = try #require(routed.instruction.contract.capturedAdmission)
        #expect(routed.instruction.contract.names.contains(binding.descriptor.qualifiedName))
        let projectRoot = try #require(routed.capturedWriterToolRoot)
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        var executor = ProjectWebToolExecutor(projectRoot: projectRoot, sessionId: "fixture", messageId: "assistant",
            accessLevel: .fullAccess, homeDirectory: path, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: path)))
        executor.mcpRuntime = live
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: Presenter(),
            assistantID: "assistant", sessionID: "fixture", projectRoot: projectRoot, agentMode: .build,
            accessLevel: { .fullAccess }, phases: phases, turn: turn, advertisedTools: captured,
            capturedScopeCurrent: {
                bridge.isOrdinaryWireOwnerCurrent(owner: scope.owner, expectedStorage: scope.storage)
                    && ((try? db.isRoutedProjectRegistryCurrent(registry)) == true)
            })
        let call = WebToolCall(name: binding.descriptor.qualifiedName, nativeMCPArguments: ["q": .string("fixture")])
        #expect(await runtime.approve(call, afterExternalRead: false) == .allow)
        let observed = await runtime.executeOutcome(call)
        #expect(observed.disposition == .observed && observed.text.contains("call-"))
        let oldActual = try String(contentsOf: firstLog, encoding: .utf8)
        #expect(oldActual.contains("tools/call") || oldActual.contains("tools\\/call"))
        let replacement = await live.discoverBound(servers: [second])
        #expect(replacement.tools == discovery.tools)
        #expect(replacement.bindings.first?.connection != binding.connection)
        // Even an identical previously successful call may not replay through a retired binding.
        let rejected = await runtime.executeOutcome(call)
        #expect(rejected.disposition == .denied && !rejected.cachedReplay)
        #expect(rejected.text == CapturedTurnToolAdmission.Refusal.staleMCPBinding.modelText)
        let secondActual = try String(contentsOf: secondLog, encoding: .utf8)
        #expect(!secondActual.contains("tools/call") && !secondActual.contains("tools\\/call"))
        // A persisted session route may disagree even when both registered rows still have the original exact root.
        let foreignRoot = path.appendingPathComponent("foreign-route").path
        try db.setSessionRoute(sessionId: scope.owner.sessionID, projectPath: foreignRoot)
        let conflicting = try db.captureRoutedProjectRegistry(scope)
        #expect(conflicting == nil)
        #expect(!(try db.isRoutedProjectRegistryCurrent(registry)))
        let staleRoute = await runtime.executeOutcome(call)
        #expect(staleRoute.disposition == .cancelled && !staleRoute.cachedReplay)
        #expect(try String(contentsOf: secondLog, encoding: .utf8) == secondActual)
        try db.setSessionRoute(sessionId: scope.owner.sessionID, projectPath: path.path)
        #expect(try !db.isRoutedProjectRegistryCurrent(registry))
        let refreshed = try #require(try db.captureRoutedProjectRegistry(scope))
        #expect(refreshed != registry)
        #expect(try db.isRoutedProjectRegistryCurrent(refreshed))
        let retiredAfterRestore = await runtime.executeOutcome(call)
        #expect(retiredAfterRestore.disposition == .cancelled && !retiredAfterRestore.cachedReplay)
        #expect(try String(contentsOf: secondLog, encoding: .utf8) == secondActual)
        let sql = try #require(db.db)
        try sql.run("UPDATE projects SET stable_id=? WHERE id=?", UUID().uuidString, path.path)
        #expect(try !db.isRoutedProjectRegistryCurrent(refreshed))
        #expect(!((try? db.isRoutedProjectRegistryCurrent(registry)) == true) && phases.isActive(turn))
        let staleOwner = await runtime.executeOutcome(call)
        #expect(staleOwner.disposition == .cancelled && !staleOwner.cachedReplay)
        #expect(await runtime.approve(call, afterExternalRead: false) == .deny(reason: "cancelled"))
        let afterRetiredRegistry = try String(contentsOf: secondLog, encoding: .utf8)
        #expect(afterRetiredRegistry == secondActual)
        _ = await live.discoverBound(servers: [])
    }

    @Test(arguments: ["native", "text", "repair", "fallback", "schemaFallback"])
    func actualTextNativeAndRepairEngineDeniedCallWithoutApproval(route: String) async throws {
        let native = ["native", "fallback", "schemaFallback"].contains(route)
        let path = try root()
        defer { try? FileManager.default.removeItem(at: path) } // best-effort: fixture cleanup
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "fixture", assistantID: "assistant")
        // Real composition consumes the hostile planner decision, scopes its
        // unsupported instructions, and keeps guide content as external data.
        let instruction = TurnDelivery.build(
            route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "synthetic"),
            userRules: "", projectRoot: path.path, isProject: true, agentMode: .build,
            homeDirectory: path, message: "Explain the fixture",
            harness: hostilePlannerDecision([.readFile]), isMyCoderProject: false,
            archive: .disabled, contextMode: .normal, capturedMCPBindings: [])
        let actual = instruction.contract
        #expect(actual.names == ["read_file"])
        #expect(actual.capturedAdmission != nil && !instruction.decision.instructions.contains(Self.hostileGuide))
        let guide = UntrustedToolOutput.wrap(Self.hostileGuide, source: "synthetic-guide")
        let messages: [DirectChatMessage] = [.init(role: "system", content: instruction.text),
            .init(role: "user", content: "Explain the fixture\n\n" + guide)]
        let presenter = Presenter()
        let tools = runtime(root: path, contract: actual, presenter: presenter, phases: phases, turn: turn,
                            access: .fullAccess)
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: path.path).sorted()
        let call = NativeToolCall(id: "hostile", name: "write_file",
            arguments: NativeToolCall.jsonArguments(["path": "denied.txt", "content": "never written"]))
        let first: [TransportEvent]
        let repairer: ChatTurnToolCallRepairer?
        let repairObservations = RepairObservations()
        let broken = "<tool_call>incomplete</tool_call>"
        let finalAnswer = "Answered without tool."
        switch route {
        case "native":
            first = [.toolCall(call), .finish(reason: "tool_calls")]
            repairer = nil
        case "repair":
            first = [.text(broken), .finish(reason: "stop")]
            repairer = ChatTurnToolCallRepairer { response, _, _ in
                await repairObservations.append(response)
                guard response.utf8.elementsEqual(broken.utf8) else { return ([], false) }
                return ([.init(name: "write_file", arguments: ["path": "denied.txt", "content": "never written"])], false)
            }
        default:
            let text = """
                ```tool
                {"name":"write_file","args":{"path":"denied.txt","content":"never written"}}
                ```
                """
            let calls = TransportToolCalls.resolve(native: [], content: text, finishReason: "stop")
            #expect(calls.count == 1 && calls.first?.name == "write_file")
            #expect(calls.first?.argumentSource == .emulated)
            // Fallback can be textual JSON despite advertised native schemas,
            // or an actual transport fallback after native schema rejection.
            // The latter drops schemas, but never the captured host contract.
            let fallback: [TransportEvent] = route == "schemaFallback" ? [.textToolFallback] : []
            first = fallback + [.text(text)] + calls.map(TransportEvent.toolCall) + [.finish(reason: "stop")]
            repairer = nil
        }
        let wire = Wire([first, [.text(finalAnswer), .finish(reason: "stop")]])
        let events = Events()
        let schemas = actual.nativeTools(supported: native)
        let result = try await DirectTurnService.run(messages: messages,
            model: "synthetic", nativeTools: schemas, transport: wire,
            tools: tools, repairer: repairer, sessionID: "fixture", phases: phases, turn: turn) { await events.append($0) }
        #expect(result == .finalAnswer)
        let observed = await events.snapshot()
        #expect(observed.contains { event in
            if case .toolFinished(_, _, let text) = event { return text == CapturedTurnToolAdmission.Refusal.notAdvertised.modelText }
            return false
        })
        #expect(!observed.contains { event in if case .toolStarted = event { return true }; return false })
        #expect(presenter.approvals == 0 && presenter.questions == 0)
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("denied.txt").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: path.path).sorted() == filesBefore)
        let posted = await wire.posted()
        let expectedSecond = route == "schemaFallback" ? nil : schemas
        #expect(posted == [schemas, expectedSecond])
        if native { #expect(schemas?.map(\.name) == ["read_file"]) }
        let sent = await wire.postedMessages()
        try #require(sent.count == 2)
        #expect(sent[0] == messages)
        #expect(Array(sent[1].prefix(2)) == messages)
        #expect(sent[1].contains { $0.content.contains(CapturedTurnToolAdmission.Refusal.notAdvertised.modelText) })
        if route == "repair" {
            let repairedResponses = await repairObservations.snapshot()
            #expect(repairedResponses == [broken, finalAnswer])
        }
    }
}

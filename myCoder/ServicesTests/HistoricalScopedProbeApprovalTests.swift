import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Same API and fixture bytes on c47e686a and its Astra successor. The real
/// engine and registered-project approval/provenance adapters are exercised;
/// execution and provider response are deliberately synthetic on both sides.
@MainActor
@Suite("Historical scoped toolchain probe approval", .serialized)
struct HistoricalScopedProbeApprovalTests {
    @MainActor
    private final class Presenter: TurnApprovalPresenter {
        // These members also compile on the older presenter protocol, whose
        // production runtime did not yet consume delegated decisions.
        let delegatesToolDecisions: Bool
        private(set) var shown: [PendingToolApproval] = []
        private(set) var assessed: [PendingToolApproval] = []

        init(delegated: Bool) { delegatesToolDecisions = delegated }

        func assessTool(_ proposal: PendingToolApproval) async -> Bool? {
            assessed.append(proposal)
            return true
        }

        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            shown.append(contentsOf: approvals)
        }

        // A simulated direct user permits the original metadata/external read
        // if asked, but never supplies consent for either project mutation.
        // Both revisions use exactly the same simulated decision.
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool {
            approval.tool == "run_command" || approval.tool == "read_file"
        }

        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    private actor ScriptedWire: ChatTransport {
        enum FixtureError: Error { case unexpectedRound }
        private var rounds: [[TransportEvent]]

        init(calls: [NativeToolCall]) {
            rounds = calls.map { [.toolCall($0), .finish(reason: "tool_calls")] }
            rounds.append([.text("Synthetic fixture finished."), .finish(reason: "stop")])
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !rounds.isEmpty else { throw FixtureError.unexpectedRound }
            let events = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }

    private actor EffectFreeExecutor: TurnToolExecuting {
        let real: ChatTurnToolExecutor
        private(set) var admitted: [String] = []
        private(set) var sourceEvents: [String] = []

        init(real: ChatTurnToolExecutor) { self.real = real }

        func externalSource(of call: WebToolCall) async -> String? { await real.externalSource(of: call) }

        func execute(_ call: WebToolCall) async -> String {
            admitted.append(call.name)
            // Never delegate execution to the installed toolchain or local
            // file updater. Only the real approval path decides which of
            // these explicitly synthetic dispatch acknowledgments occurs.
            switch call.name {
            case "run_command":
                return "/fixture/toolchain/node\n/fixture/toolchain/python3\nv22.15.0\nPython 3.12.4\n(exit 0)"
            case "read_file":
                return "SYNTHETIC_EXTERNAL_SOURCE"
            case "write_file", "edit_file":
                return "Synthetic admission receipt, no filesystem effect."
            default:
                return "error: unexpected fixture operation"
            }
        }

        func recordSource(_ source: String) { sourceEvents.append(source) }
    }

    /// Both access configurations are intentional. Automatic editing isolates
    /// the incorrect external-read veto; ask-before with a delegated presenter
    /// also exercises the original orchestrator's routine edit scenario.
    @Test("A local toolchain probe does not require the next owned writes to be approved, while an outside read does",
          arguments: [false, true], [false, true])
    func gateAfterRead(external: Bool, delegated: Bool) async throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("mycoder-historical-probe-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let project = base.appendingPathComponent("project", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        for directory in [base, project, home] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                      attributes: [.posixPermissions: 0o700])
        }
        let local = project.appendingPathComponent("fixture.txt")
        let outside = home.appendingPathComponent("outside.txt")
        try "before".write(to: local, atomically: true, encoding: .utf8)
        try "SYNTHETIC_EXTERNAL_SOURCE".write(to: outside, atomically: true, encoding: .utf8)

        let registered = ProjectRegistryEntry(path: project.path)
        let root = registered.path
        let owner = ChatSession(id: UUID().uuidString, directory: root)
        let assistant = UUID().uuidString
        let access: AccessLevel = delegated ? .askBeforeChanges : .editAutomatically
        let services = ToolRuntimeServices(lsp: LSPManager(homeDirectory: home))
        var executor = ProjectWebToolExecutor(projectRoot: root, sessionId: owner.id, messageId: assistant,
            accessLevel: access, homeDirectory: home, services: services)
        let projectScope = try #require(ProjectContinuationEvidence.projectSearchScope(
            session: owner, registeredProjects: [registered], workingDirectory: root, isProjectless: false))
        executor.projectSearchScope = projectScope
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: owner.id, assistantID: assistant)
        let presenter = Presenter(delegated: delegated)
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(),
            presenter: presenter, assistantID: assistant, sessionID: owner.id, projectRoot: root,
            agentMode: .build, accessLevel: { access }, phases: phases, turn: turn)
        let adapters = runtime.engineAdapters()
        let effects = EffectFreeExecutor(real: adapters.executor)

        // Exact originally reported command, not a weaker synthetic command.
        let probe = "which node python3 && node --version 2>/dev/null; python3 --version 2>/dev/null"
        let sourceName = external ? "read_file" : "run_command"
        let sourceArguments = external ? ["path": outside.path] : ["command": probe]
        let source = NativeToolCall(id: "source", name: sourceName,
                                    arguments: NativeToolCall.jsonArguments(sourceArguments))
        let write = NativeToolCall(id: "write", name: "write_file", arguments: NativeToolCall.jsonArguments(
            ["path": "fixture.txt", "content": "before"]))
        let edit = NativeToolCall(id: "edit", name: "edit_file", arguments: NativeToolCall.jsonArguments(
            ["path": "fixture.txt", "old": "before", "new": "after"]))
        let sourceCall = WebToolCall(name: sourceName, arguments: sourceArguments)
        let expectedSource: String? = external ? "read_file:" + outside.path : nil
        #expect(await adapters.executor.externalSource(of: sourceCall) == expectedSource)

        // The actual engine discovers provenance after each admitted result
        // and decides whether the next result must obtain a real user card.
        let engine = TurnEngine(transport: ScriptedWire(calls: [source, write, edit]),
                                executor: effects, approvals: adapters.approvals)
        try await engine.run(TurnRequest(messages: [DirectChatMessage(role: "user",
            content: "Read the metadata, then update the fixture.")], model: "synthetic")) { event in
            if case .externalSourceRead(let source) = event { await effects.recordSource(source) }
        }

        let cards = presenter.shown.map(\.tool)
        let admitted = await effects.admitted
        let sources = await effects.sourceEvents
        if let expectedSource {
            #expect(sources == [expectedSource])
            #expect(cards == ["read_file", "write_file", "edit_file"])
            let mutationsRequireUser = presenter.shown.filter { $0.tool != "read_file" }
                .allSatisfy { $0.requiresUserVerdict }
            #expect(mutationsRequireUser)
            #expect(admitted == ["read_file"])
        } else {
            #expect(sources.isEmpty)
            #expect(cards.isEmpty, "A local runtime metadata check must not ask for a card or taint subsequent project edits")
            #expect(admitted == ["run_command", "write_file", "edit_file"])
        }
        #expect(presenter.assessed.isEmpty)
        // This fixture certifies only the actual gate/classification path.
        // Never claim physical effect; a same-byte file verifies isolation.
        #expect(try String(contentsOf: local, encoding: .utf8) == "before")
        #expect(await services.backgroundCommands.snapshot().isEmpty)
    }
}

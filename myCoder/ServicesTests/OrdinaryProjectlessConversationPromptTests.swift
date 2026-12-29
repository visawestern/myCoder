import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Ordinary projectless conversation prompt and tool contract")
struct OrdinaryProjectlessConversationPromptTests {
    private enum FixtureFailure: Error { case unexpectedRequest }

    private actor Transport: ChatTransport {
        private var rounds: [[TransportEvent]]
        private var histories: [[String]] = []
        private var nativeNames: [[String]] = []

        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !rounds.isEmpty else { throw FixtureFailure.unexpectedRequest }
            histories.append(request.messages.map { "\($0.role):\($0.content)" })
            nativeNames.append(request.tools?.map(\.name) ?? [])
            let events = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }

        func receipt() -> ([[String]], [[String]]) { (histories, nativeNames) }
    }

    private actor Record {
        private var events: [TurnEvent] = []
        func receive(_ event: TurnEvent) { events.append(event) }
        func snapshot() -> [TurnEvent] { events }
    }

    private final class Presenter: TurnApprovalPresenter {
        var requested = 0
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) { requested += approvals.count }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @Test("Ordinary ambiguous status and continue still reach the model as full supplied dialogue", arguments: [
        "status", "status?", "продолжай",
    ])
    func ordinaryConversationUsesModel(message: String) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let instruction = build(root: root, message: message)
        let route = SendRoute.openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "fixture")
        let originalContract = TurnToolContract(
            decision: TaskInstructionCatalog.harness(message: message), message: message,
            route: route, agentMode: .plan, profile: nil, size: .large,
            goal: false, all: false, plannerUnavailable: false, mcpTools: [])
        #expect(instruction.contract.names == originalContract.names)
        #expect(instruction.contract.names.contains("list_dir"))
        #expect(instruction.text.contains("A bare status or continue request with no established subject calls for one focused clarification"))
        #expect(!instruction.text.contains("Concrete example (list cwd):"))
        #expect(!instruction.text.contains("Policy: inspect first"))
        #expect(!instruction.text.contains("You are Claude Code, the agentic coding assistant in the user's project"))
        #expect(instruction.text.contains("Do not enumerate directories, run commands, or test access merely to start a conversation"))
        #expect(instruction.text.contains("established task whose plan actually needs tracking"))
        #expect(instruction.text.contains("FIXTURE_OWNER_RULE"))
        #expect(instruction.blocks.first(where: { $0.title == "Safety" })?.text.contains("Before ANY restore/rollback") == true)
        #expect(!instruction.text.contains("paths outside the project are blocked."))

        let prior = [DirectChatMessage(role: "user", content: "Synthetic first question"),
                     DirectChatMessage(role: "assistant", content: "Synthetic previous response")]
        let messages = [DirectChatMessage(role: "system", content: instruction.text)]
            + prior + [DirectChatMessage(role: "user", content: message)]
        let transport = Transport([[.text("Which task do you mean?"), .finish(reason: "stop")]])
        let (result, events, approvals) = try await run(root: root, instruction: instruction,
                                                       messages: messages, transport: transport)
        let (histories, schemas) = await transport.receipt()
        #expect(result == .finalAnswer)
        #expect(histories == [messages.map { "\($0.role):\($0.content)" }])
        #expect(schemas == [instruction.contract.names])
        #expect(events.contains(.text("Which task do you mean?")))
        #expect(!events.contains { event in
            switch event {
            case .toolStarted, .toolFinished: return true
            default: return false
            }
        })
        #expect(approvals == 0)
    }

    @Test("A separately explicit local read still executes through the real ordinary runtime")
    func explicitlyRequestedReadIsNotDeniedByPromptPolicy() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = "SYNTHETIC_EXPLICIT_READ_MARKER"
        try Data().write(to: root.appendingPathComponent(marker))
        let prompt = "Please list the explicitly requested fixture directory \(root.path)"
        let instruction = build(root: root, message: prompt)
        let messages = [DirectChatMessage(role: "system", content: instruction.text),
                        DirectChatMessage(role: "user", content: prompt)]
        let call = NativeToolCall(id: "explicit", name: "list_dir",
                                  arguments: NativeToolCall.jsonArguments(["path": root.path]))
        let transport = Transport([[.toolCall(call), .finish(reason: "tool_calls")],
                                   [.text("Read completed."), .finish(reason: "stop")]])
        let (result, events, approvals) = try await run(root: root, instruction: instruction,
                                                       messages: messages, transport: transport)
        let (histories, _) = await transport.receipt()
        #expect(result == .finalAnswer)
        #expect(approvals == 0)
        #expect(events.contains(.toolFinished(tool: "list_dir", callID: "explicit", result: marker)))
        #expect(histories.count == 2)
        #expect(histories.last?.contains("tool:\(marker)") == true)
    }

    private func build(root: URL, message: String, contextMode: ContextMode? = .normal) -> TurnDelivery.Instruction {
        TurnDelivery.build(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "fixture"),
                           userRules: "FIXTURE_OWNER_RULE", projectRoot: root.path, isProject: false,
                           agentMode: .plan, contextLimitTokens: 128_000, homeDirectory: root,
                           message: message, contextMode: contextMode)
    }

    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
            "mycoder-conversation-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return root
    }

    private func run(root: URL, instruction: TurnDelivery.Instruction,
                     messages: [DirectChatMessage], transport: Transport) async throws
        -> (TurnEngine.Completion, [TurnEvent], Int) {
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "synthetic-chat", assistantID: "synthetic-assistant")
        let presenter = Presenter()
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .askBeforeChanges,
                                              isProjectless: true, homeDirectory: root,
                                              services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        let runtime = LocalTurnToolRuntime(
            executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: "synthetic-assistant", sessionID: "synthetic-chat", projectRoot: root.path,
            agentMode: .plan, accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
        let record = Record()
        let completion = try await DirectTurnService.run(
            messages: messages, model: "fixture", nativeTools: instruction.contract.nativeTools(supported: true),
            transport: transport, tools: runtime, sessionID: "synthetic-chat", phases: phases, turn: turn
        ) { await record.receive($0) }
        return (completion, await record.snapshot(), presenter.requested)
    }
}

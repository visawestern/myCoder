import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@MainActor
@Suite("Legacy Serve delegation-only contract, manual path unchanged")
struct LegacyServeDelegationContractTests {
    @MainActor private final class Presenter: TurnApprovalPresenter {
        var delegatesToolDecisions = true
        var cards: [PendingToolApproval] = []
        var assessments = 0
        func assessTool(_ approval: PendingToolApproval) async -> Bool? { assessments += 1; return true }
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            cards.append(contentsOf: approvals)
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @MainActor private final class Current {
        var value = true
    }

    @Test("Exact advertised legacy write auto-applies once; omitted tool stays manual; retired owner never physically applies", arguments: [false, true])
    func legacyMembershipAndLateOwner(localOnly: Bool) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("legacy-serve-contract-" + UUID().uuidString, isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        for path in [project, home] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        }
        let register = ProjectRegistryEntry(path: project.path)
        let session = UUID().uuidString
        let assistant = UUID().uuidString
        var executor = ProjectWebToolExecutor(projectRoot: register.path, sessionId: session, messageId: assistant,
            accessLevel: .askBeforeChanges, homeDirectory: home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: home)))
        executor.projectSearchScope = ProjectContinuationEvidence.projectSearchScope(
            session: ChatSession(id: session, directory: register.path), registeredProjects: [register],
            workingDirectory: register.path, isProjectless: false)
        try #require(executor.projectSearchScope?.matches(sessionID: session, workingDirectory: register.path) == true)
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: session, assistantID: assistant)
        let presenter = Presenter()
        presenter.delegatesToolDecisions = !localOnly
        let current = Current()
        var editCheck: (@MainActor () -> Bool)?
        if localOnly { editCheck = { current.value } }
        let included = contract(tools: [.readFile, .writeFile])
        let excluded = contract(tools: [.readFile])
        try #require(included.names.contains("write_file") && !excluded.names.contains("write_file"))

        let visibleManual = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: assistant, sessionID: session, projectRoot: register.path, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: phases, turn: turn,
            capturedScopeCurrent: { current.value }, legacyDelegationTools: CapturedTurnToolAdmission(contract: excluded),
            localEditCurrent: editCheck)
        let omitted = WebToolCall(name: "write_file", arguments: ["path": "omitted.txt", "content": "no"])
        if case .deny = await visibleManual.approve(omitted, afterExternalRead: false) {} else {
            Issue.record("Unadvertised legacy delegated write escaped the real manual card")
        }
        #expect(presenter.cards.count == 1 && presenter.assessments == 0)
        #expect(!FileManager.default.fileExists(atPath: project.appendingPathComponent("omitted.txt").path))

        let delegated = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: assistant, sessionID: session, projectRoot: register.path, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: phases, turn: turn,
            capturedScopeCurrent: { current.value }, legacyDelegationTools: CapturedTurnToolAdmission(contract: included),
            localEditCurrent: editCheck)
        let permitted = WebToolCall(name: "write_file", arguments: ["path": "permitted.txt", "content": "yes"])
        try #require(await delegated.approve(permitted, afterExternalRead: false) == .allow)
        let result = await delegated.executeOutcome(permitted)
        #expect(result.disposition == .observed)
        #expect(try String(contentsOf: project.appendingPathComponent("permitted.txt"), encoding: .utf8) == "yes")
        #expect(presenter.cards.count == 1 && presenter.assessments == 0)

        if localOnly {
            let external = WebToolCall(name: "write_file", arguments: ["path": "after.txt", "content": "no"])
            #expect(await delegated.approve(external, afterExternalRead: true) != .allow)
            #expect(presenter.cards.last?.requiresUserVerdict == true)
            let secret = WebToolCall(name: "write_file", arguments: ["path": ".env", "content": "no"])
            #expect(await delegated.approve(secret, afterExternalRead: false) != .allow)
            #expect(presenter.cards.count == 3 && presenter.assessments == 0)
            presenter.cards.removeLast(2)
        }
        let stale = WebToolCall(name: "write_file", arguments: ["path": "stale.txt", "content": "no"])
        try #require(await delegated.approve(stale, afterExternalRead: false) == .allow)
        current.value = false
        let rejected = await delegated.executeOutcome(stale)
        #expect(rejected.disposition == .cancelled || rejected.disposition == .denied)
        #expect(!FileManager.default.fileExists(atPath: project.appendingPathComponent("stale.txt").path))
        #expect(presenter.cards.count == 1 && presenter.assessments == 0)
    }

    @Test func projectEditsRequireExplicitAuthoredIntent() {
        for request in ["сделай 3D html аквариума с реалистичными рыбками", "Создай файл index.html",
                        "Check Node/Python, write before to tests/test_aquarium.py, edit and read it back.",
                        "Write code in tests/test_aquarium.py."] {
            #expect(TaskGuidanceProfileSelection.requestsProjectEdit(request))
        }
        for request in ["привет", "продолжай", "/goal new", "создай файл, но не трогай код",
                        "Only explain how to create a file", "Write code only as an example",
                        "проверь доступ", "Do not write code", "«создай файл»"] {
            #expect(!TaskGuidanceProfileSelection.requestsProjectEdit(request))
        }
    }

    private func contract(tools: [WebEmulatedTool]) -> TurnToolContract {
        let decision = HarnessDecision(intent: .research, profile: .standard, modules: [],
            instructions: [], usesPlannerInstructions: true, source: .planner,
            reason: "Synthetic legacy boundary", isGeneral: false, tools: tools)
        return TurnToolContract(decision: decision, message: "Inspect the fixture", route: .mimoServe,
            agentMode: .build, profile: nil, size: .large, goal: false, all: false,
            plannerUnavailable: false, mcpTools: [])
    }
}

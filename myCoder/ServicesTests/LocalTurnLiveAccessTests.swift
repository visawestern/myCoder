import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
struct LocalTurnLiveAccessTests {
    private let path = "docs/detailed-plan.md"
    private let session = "live-access-fixture"

    /// The tool dispatcher writes this fixture only to its real in-memory plan
    /// store. There is no shell command, network transport or disk write.
    private func makeRuntime(
        captured: AccessLevel, current: Permission, presenter: Presenter
    ) -> LocalTurnToolRuntime {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("virtual-access-\(UUID().uuidString)").path
        var executor = ProjectWebToolExecutor(projectRoot: root, sessionId: session, accessLevel: captured)
        executor.planWorkspaceRedirect = true
        return LocalTurnToolRuntime(
            executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: "answer", sessionID: session, projectRoot: root,
            agentMode: .build, accessLevel: { current.level }, phases: TurnPhaseCenter()
        )
    }

    @Test("Revocation after automatic approval stops dispatch; an explicit verdict can still run that call")
    func permissionTightenedBetweenApprovalAndExecution() async throws {
        let current = Permission(.editAutomatically)
        let presenter = Presenter()
        let tools = makeRuntime(captured: .editAutomatically, current: current, presenter: presenter)
        let call = WebToolCall(name: "write_file", arguments: ["path": path, "content": "virtual proof"])
        #expect(await tools.approve(call, afterExternalRead: false) == .allow)
        #expect(presenter.shown.isEmpty)

        current.level = .askBeforeChanges
        let refused = await tools.executeOutcome(call)
        #expect(refused.disposition == .denied)
        #expect(refused.text.contains("not executed"))
        #expect(refused.text.contains(AccessLevel.askBeforeChanges.rawValue))
        #expect(await tools.executor.services.planWorkspaces.exists(sessionID: session, relativePath: path) == false)

        // The earlier automatic refusal is not a cached tool result.
        #expect(await tools.approve(call, afterExternalRead: false) == .allow)
        #expect(presenter.shown.map(\.tool) == ["write_file"])
        let approved = await tools.execute(call)
        #expect(approved.hasPrefix("ok"))
        #expect(try await tools.executor.services.planWorkspaces.read(sessionID: session, relativePath: path)
            == "virtual proof")
    }

    @Test("A tighter level that still permits this call does not stop it")
    func compatibleTighteningKeepsTheSameResult() async {
        let current = Permission(.fullAccess)
        let tools = makeRuntime(captured: .fullAccess, current: current, presenter: Presenter())
        let call = WebToolCall(name: "write_file", arguments: ["path": path, "content": "allowed at both"])
        #expect(await tools.approve(call, afterExternalRead: false) == .allow)
        current.level = .editAutomatically
        #expect(await tools.execute(call).hasPrefix("ok"))
        #expect(await tools.executor.services.planWorkspaces.exists(sessionID: session, relativePath: path))
    }

    @Test("A more permissive live setting cannot widen the captured permission")
    func newSettingDoesNotWidenTurnPermission() async {
        let current = Permission(.fullAccess)
        let tools = makeRuntime(captured: .askBeforeChanges, current: current, presenter: Presenter())
        let call = WebToolCall(name: "write_file", arguments: ["path": path, "content": "must stay absent"])
        #expect(await tools.approve(call, afterExternalRead: false) == .allow)
        #expect(await tools.execute(call).contains("not executed"))
        #expect(await tools.executor.services.planWorkspaces.exists(sessionID: session, relativePath: path) == false)
    }

    @Test("A retired exact owner cannot return observed or cached results")
    func retiredOwnerHasTypedCancellation() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("virtual-stopped-" + UUID().uuidString)
        let phases = TurnPhaseCenter()
        let old = phases.begin(sessionID: session, assistantID: "answer")
        let state = DirectTurnEngineState()
        let tools = LocalTurnToolRuntime(executor: ProjectWebToolExecutor(projectRoot: root.path,
            sessionId: session, accessLevel: .fullAccess, homeDirectory: root,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root))),
            state: state, presenter: Presenter(), assistantID: "answer", sessionID: session,
            projectRoot: root.path, agentMode: .build, accessLevel: { .fullAccess }, phases: phases, turn: old)
        _ = phases.begin(sessionID: session, assistantID: "answer")
        let result = await tools.executeOutcome(WebToolCall(name: "read_file", arguments: ["path": "missing"]))
        #expect(result.disposition == .cancelled)
        #expect(!result.repeatBlocked && !result.cachedReplay && !result.mayHaveResultProvenance)
        #expect(result.text.contains("not executed"))
    }

    private final class Permission {
        var level: AccessLevel
        init(_ level: AccessLevel) { self.level = level }
    }

    private final class Presenter: TurnApprovalPresenter {
        private(set) var shown: [PendingToolApproval] = []
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            shown.append(contentsOf: approvals)
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { true }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }
}

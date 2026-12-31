#if DEBUG
import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Test-local physical adapter records the production DirectChatClient body;
/// there is no global model provider, real socket, or injected permission.
private actor CapturedOrchestratorApprovalWire: DirectChatTransport {
    private(set) var bodies: [Data] = []
    private var beforeReply: (@MainActor @Sendable () -> Void)?

    func stopNext(_ action: @escaping @MainActor @Sendable () -> Void) { beforeReply = action }

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        guard url == "http://127.0.0.1:1/v1/chat/completions" else { return nil }
        bodies.append(body)
        if let action = beforeReply {
            beforeReply = nil
            await action()
        }
        return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"{\"approved\": true}"},"finish_reason":"stop"}]}"#.utf8))
    }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
}

extension NativeMountedTaskGuidanceComposerTests {
    /// - Input: actual compiled native original human, saved scope and active assistant.
    /// - Output: original mode remains bound while foreign mode changes; stale human/Stop no verdict.
    /// - What: exercise production presenter and owned model dispatch with isolated synthetic response.
    /// - Dependencies: actual mounted fixture, exact Storage witness and owned route transport.
    @MainActor func verifyOwnedOrchestratorAuthority(panel: ChatPanelView, state: AppState, store: MessageStore,
        prepared: DirectSendPreparationResult, input: PointTaskGuidanceDispatchInput,
        predecessor: OrdinaryStoredHistoryScope, turn: TurnPhaseCenter.Turn, stopDuringAssessment: Bool) async throws {
        let wire = CapturedOrchestratorApprovalWire()
        let noDelegation = ChatApprovalPresenter(view: panel, turn: turn)
        #expect(!noDelegation.delegatesToolDecisions)
        #expect(CapturedOrchestratorToolAuthority.capture(view: panel, turn: turn, history: .pointContext,
            point: input, predecessor: predecessor, projectRoot: prepared.capturedToolRoot,
            mode: .build, transport: wire) == nil)
        let authority = try #require(CapturedOrchestratorToolAuthority.capture(view: panel, turn: turn,
            history: .orchestrator, point: input, predecessor: predecessor,
            projectRoot: prepared.capturedToolRoot, mode: .build, transport: wire))
        let presenter = ChatApprovalPresenter(view: panel, turn: turn, delegation: authority)
        try #require(presenter.delegatesToolDecisions)
        let foreign = try #require(state.sessions.first { $0.id != predecessor.owner.sessionID })
        try state.databaseBridge.db.insertMessage(id: UUID().uuidString, sessionId: foreign.id,
            role: "user", content: "FOREIGN_CHAT_MUST_NOT_AUTHORIZE", isFinished: true)
        state.selectedSession = foreign
        store.currentSessionID = foreign.id
        state.contextMode = .normal
        #expect(state.effectiveContextMode == .normal)
        #expect(!noDelegation.delegatesToolDecisions)
        try #require(presenter.delegatesToolDecisions)
        for critical in [
            PendingToolApproval(callID: "destructive", tool: "run_command", message: "critical", isDestructive: true),
            PendingToolApproval(callID: "outside", tool: "write_file", message: "outside", accessGrant: "/foreign"),
            PendingToolApproval(callID: "manual", tool: "run_command", message: "manual", requiresUserVerdict: true)
        ] {
            #expect(await presenter.assessTool(critical) == nil)
        }
        #expect(await wire.bodies.isEmpty)
        let allowedProposal = PendingToolApproval(callID: "assessment", tool: "run_command",
            message: "Synthetic scoped project test")
        #expect(await presenter.assessTool(allowedProposal) == true)
        let initialBodies = await wire.bodies
        try #require(initialBodies.count == 1)
        let decoded = try JSONValue.decode(initialBodies[0])
        let messages = try #require(decoded.objectValue?["messages"]?.arrayValue)
        let user = try #require(messages.last?.objectValue?["content"]?.stringValue)
        #expect(user.contains(input.preflight.rawPrompt))
        #expect(!user.contains("FOREIGN_CHAT_MUST_NOT_AUTHORIZE"))
        #expect(messages.first?.objectValue?["content"]?.stringValue == OrchestratorAutoAnswerLogic.approvalSystemPrompt)
        if stopDuringAssessment {
            // The fake transport delays its actual reply until the original phase
            // has been revoked, so a positive model verdict cannot escape Stop.
            await wire.stopNext {
                _ = state.endGeneration(turn, phase: .cancelled)
            }
            #expect(await presenter.assessTool(allowedProposal) == nil)
            #expect(await wire.bodies.count == 2)
        } else {
            try state.databaseBridge.db.insertMessage(id: UUID().uuidString, sessionId: predecessor.owner.sessionID,
                role: "user", content: "REPLACEMENT_MUST_NOT_AUTHORIZE", isFinished: true)
            #expect(!presenter.delegatesToolDecisions)
            #expect(await presenter.assessTool(allowedProposal) == nil)
            #expect(await wire.bodies.count == 1)
        }
        #expect(!presenter.delegatesToolDecisions)
    }
}
#endif

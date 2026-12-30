import SwiftUI
import MyCoderCore
import MyCoderServices

/// Nested retries and quality-gate continuations each own their candidate.
@MainActor
final class ChatCompletionCandidate {
    @TaskLocal static var current: ChatCompletionCandidate?
    var turn: TurnPhaseCenter.Turn?
    enum DispatchedGuidance {
        case retained(DispatchedTaskGuidanceReviewReceipt)
        case heldPoint(HeldPointGuidanceReview)
        case unavailable
    }
    private(set) var dispatchedGuidance: DispatchedGuidance?

    /// Retained point/orchestrator review provenance, not an H05 proof or permission to run a reviewer.
    struct HeldPointGuidanceReview: Equatable {
        let scope: TaskGuidanceOwnerReceipt.Scope
        let receipt: TaskGuidanceCardPlan.Receipt
        let humanID: Data
        let assistantID: Data
        let attemptID: UUID
    }

    /// - Input: originally admitted Point/Orchestrator dispatch and actual request-start evidence.
    /// - Output: held typed provenance, or sticky unavailable state.
    /// - What: no ordinary H05 terminal ledger or legacy human-shaped assessment is fabricated.
    /// - Dependencies: captured task plan, stored Point request, exact live attempt.
    func observeDispatchedPointGuidance(_ input: PointTaskGuidanceDispatchInput,
                                        turn: TurnPhaseCenter.Turn, physicallyStarted: Bool) {
        if case .unavailable? = dispatchedGuidance { return }
        let original = input.preflight.provisional.authored.pending
        let plan = input.preflight.provisional.plan.receipt
        guard physicallyStarted, original.scope.contextMode != .normal,
              turn.ordinaryWireAttemptID == input.attemptID,
              turn.sessionID.map({ Data($0.utf8) }) == original.scope.owner.sessionID,
              turn.assistantID.map({ Data($0.utf8) }) == Data(input.expected.request.assistantID.utf8),
              original.human.rowID == Data(input.expected.request.userID.utf8),
              plan.taskOwner == original.scope.owner, plan.mode == original.scope.agentMode,
              plan.stageContext == original.scope.stage, plan.currentRequestSHA256 == original.human.promptSHA256
        else {
            dispatchedGuidance = .unavailable
            return
        }
        let held = HeldPointGuidanceReview(scope: original.scope, receipt: plan, humanID: original.human.rowID,
            assistantID: Data(input.expected.request.assistantID.utf8), attemptID: input.attemptID)
        switch dispatchedGuidance {
        case nil: dispatchedGuidance = .heldPoint(held)
        case .heldPoint(let earlier)? where earlier == held: break
        default: dispatchedGuidance = .unavailable
        }
    }

    /// - Input: exact ordinary prepared history, original plan, live attempt, phases and store.
    /// - Output: retained typed guidance receipt, or sticky unavailable state.
    /// - What: retain only validated guidance actually submitted by this H05 attempt.
    /// - Dependencies: prepared dispatch admission and immutable final composition.
    func observeDispatchedGuidance(plan: TaskGuidanceCardPlan.Plan, prepared: PreparedOrdinaryDirectHistory,
                                   turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter, store: MessageStore) {
        if case .unavailable? = dispatchedGuidance { return }
        guard prepared.binding.turn == turn,
              (try? prepared.admitDispatch(store: store, phases: phases)) != nil, // best-effort: failed admission cannot retain guidance.
              let final = prepared.taskGuidance,
              let receipt = DispatchedTaskGuidanceReviewReceipt(final: final, plan: plan) else {
            dispatchedGuidance = .unavailable
            return
        }
        switch dispatchedGuidance {
        case nil: dispatchedGuidance = .retained(receipt)
        case .retained(let earlier)? where earlier == receipt: break
        default: dispatchedGuidance = .unavailable
        }
    }
}

extension ChatPanelView {
    /// - Input: the committed turn, before review and goal creation.
    /// - Output: a candidate for the enclosing send.
    /// - What: defer a successful reply until all automatic continuations are known.
    /// - Dependencies: ChatCompletionCandidate.
    @MainActor
    package func recordCompletion(_ turn: TurnPhaseCenter.Turn) {
        if let candidate = ChatCompletionCandidate.current {
            candidate.turn = turn
        } else {
            announceCompletion(sessionID: turn.sessionID)
        }
    }

    /// - Input: sending chat and optional persisted goal transition.
    /// - Output: one sound when no user action or continuation is pending.
    /// - What: a goal in another chat cannot mute this chat.
    /// - Dependencies: GoalStore, CompletionSoundLogic, AppEnvironment.
    @MainActor
    package func announceCompletion(sessionID: String?, terminalID: UUID? = nil) {
        guard !Task.isCancelled, let sessionID,
              appState.pendingQuestionRequest?.sessionID != sessionID,
              appState.environment.approvals.pendingApprovals(in: sessionID).isEmpty,
              !messageQueue.pendingMessages.contains(where: { $0.sessionID == sessionID }) else { return }
        let goals = GoalContextLogic.visibleGoals(
            GoalStore.load(homeDirectory: FileManager.default.homeDirectoryForCurrentUser),
            context: appState.goalContext(for: sessionID))
        guard CompletionSoundLogic.canAnnounce(goals, terminalID: terminalID) else { return }
        appState.environment.completionSound.playIfNeeded(sessionID: sessionID)
    }
}

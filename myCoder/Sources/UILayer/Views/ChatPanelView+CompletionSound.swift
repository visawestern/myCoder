import SwiftUI
import MyCoderCore
import MyCoderServices

/// Nested retries and quality-gate continuations each own their candidate.
@MainActor
final class ChatCompletionCandidate {
    @TaskLocal static var current: ChatCompletionCandidate?
    var turn: TurnPhaseCenter.Turn?
    private(set) var goalSettlement: GoalReviewTerminalReceipt?

    /// - Input: this actual delivered terminal and its retained phase center.
    /// - Output: exact terminal marker for legacy goal logic, including genuine Stop/error.
    /// - What: never infer a missing outcome from the selected chat; same-candidate conflicting terminal retires.
    /// - Dependencies: GoalReviewTerminalReceipt and the actual committed delivery callback.
    func observeGoalSettlement(_ turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) {
        guard let current = GoalReviewTerminalReceipt.capture(turn, phases: phases) else { return }
        if let earlier = goalSettlement, earlier != current {
            goalSettlement = nil
            goalSettlementRetired = true
        } else if !goalSettlementRetired {
            goalSettlement = current
        }
    }

    private var goalSettlementRetired = false
    enum DispatchedGuidance {
        case retained(RetainedTaskGuidanceReviewReceipt)
        case unavailable
    }
    private(set) var dispatchedGuidance: DispatchedGuidance?

    /// - Input: originally admitted Point/Orchestrator dispatch and actual request-start evidence.
    /// - Output: retained typed Point provenance, or sticky unavailable state.
    /// - What: retain the actual physically admitted compiled receipt, never fabricate ordinary H05.
    /// - Dependencies: captured task plan, stored Point request, exact live attempt.
    func observeDispatchedPointGuidance(_ input: PointTaskGuidanceDispatchInput,
                                        turn: TurnPhaseCenter.Turn, physicallyStarted: Bool) {
        if case .unavailable? = dispatchedGuidance { return }
        guard turn.ordinaryWireAttemptID == input.attemptID,
              let receipt = PointDispatchedTaskGuidanceReviewReceipt(authored: input.preflight.provisional.authored,
                  plan: input.preflight.provisional.plan, stored: input.stored, expected: input.expected,
                  turn: turn, physicallyStarted: physicallyStarted) else {
            dispatchedGuidance = .unavailable
            return
        }
        retainReview(.point(receipt))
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
        retainReview(.ordinary(receipt))
    }

    /// - Input: exact typed guidance receipt from the actual request-start event.
    /// - Output: retained candidate state or sticky refusal if provenance conflicts.
    /// - What: allow the same receipt on later events, never replace an already-dispatched owner.
    /// - Dependencies: RetainedTaskGuidanceReviewReceipt equality.
    private func retainReview(_ receipt: RetainedTaskGuidanceReviewReceipt) {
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
            candidate.observeGoalSettlement(turn, phases: appState.environment.turnPhases)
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
            GoalStore.load(homeDirectory: appState.registryHomeDirectory),
            context: appState.goalContext(for: sessionID))
        guard CompletionSoundLogic.canAnnounce(goals, terminalID: terminalID) else { return }
        appState.environment.completionSound.playIfNeeded(sessionID: sessionID)
    }
}

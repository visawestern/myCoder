import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Retains the exact actual legacy goal terminal, original saved context and
/// visible answer/evidence. No new goal policy or model authority is created.
struct LegacyGoalReviewOwner {
    let terminal: GoalReviewTerminalReceipt
    let predecessor: OrdinaryStoredHistoryScope
    let contextMode: CompletedQualityReviewGuard.ContextModeReceipt
    let agentMode: AgentMode
    let bridge: ObjectIdentifier
    let registryHomeDirectory: URL
    let context: GoalContext
    let answer: String
    let evidence: String
    let toolEvidence: String

    var sessionID: String { predecessor.owner.sessionID }
}

extension ChatPanelView {
    /// - Input: actual delivered terminal candidate and the original pre-send saved owner/mode.
    /// - Output: exact legacy goal scope, or no call when there was no current terminal from this send.
    /// - What: typed guidance remains in its own reviewer; old visible rows and other selected chats cannot substitute.
    /// - Dependencies: exact terminal callback, saved owner and same visible terminal evidence.
    @MainActor func captureLegacyGoalReviewOwner(_ candidate: ChatCompletionCandidate,
        sessionID: String?, predecessor: OrdinaryStoredHistoryScope?,
        contextMode: CompletedQualityReviewGuard.ContextModeReceipt?, agentMode: AgentMode,
        bridge: ObjectIdentifier) -> LegacyGoalReviewOwner? {
        guard candidate.dispatchedGuidance == nil, let terminal = candidate.goalSettlement,
              let predecessor, let sessionID, let contextMode,
              terminal.turn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              predecessor.owner.sessionID.utf8.elementsEqual(sessionID.utf8),
              let row = terminal.currentRow(sessionID: sessionID, phases: appState.environment.turnPhases,
                  messages: messageStore.messages(in: sessionID)) else { return nil }
        let context = GoalContextLogic.context(chatID: sessionID, sessionDirectory: predecessor.owner.storedDirectory,
                                               selectedWorkspacePath: nil)
        let owner = LegacyGoalReviewOwner(terminal: terminal, predecessor: predecessor, contextMode: contextMode,
            agentMode: agentMode, bridge: bridge, registryHomeDirectory: appState.registryHomeDirectory,
            context: context, answer: row.content,
            evidence: TurnToolEvidence.evidenceText(parts: row.parts, fallbackContent: row.content),
            toolEvidence: TurnToolEvidence.toolsSection(parts: row.parts))
        return legacyGoalReviewOwnerIsCurrent(owner) ? owner : nil
    }

    /// - Input: exact retained goal owner and actual current phase/storage/feed.
    /// - Output: true only while original current terminal and its raw result remain unchanged.
    /// - What: local Stop may pause its original goal; the legacy model/retry path requires its original selected route.
    /// - Dependencies: saved mode receipt, exact terminal marker and predecessor settlement.
    @MainActor func legacyGoalReviewOwnerIsCurrent(_ owner: LegacyGoalReviewOwner) -> Bool {
        let state = appState
        guard !Task.isCancelled, ObjectIdentifier(state.databaseBridge) == owner.bridge,
              state.registryHomeDirectory == owner.registryHomeDirectory,
              owner.contextMode.remainsCurrent(sessionID: owner.sessionID, database: state.databaseBridge.db,
                  hasInternalModel: !state.environment.internalModels.models.isEmpty),
              state.pendingQuestionRequest?.sessionID.utf8.elementsEqual(owner.sessionID.utf8) != true,
              isSettledOrdinaryPredecessorCurrent(owner.predecessor, sessionID: owner.sessionID),
              let row = owner.terminal.currentRow(sessionID: owner.sessionID, phases: state.environment.turnPhases,
                  messages: messageStore.messages(in: owner.sessionID)),
              row.content.utf8.elementsEqual(owner.answer.utf8),
              TurnToolEvidence.evidenceText(parts: row.parts, fallbackContent: row.content).utf8.elementsEqual(owner.evidence.utf8),
              TurnToolEvidence.toolsSection(parts: row.parts).utf8.elementsEqual(owner.toolEvidence.utf8)
        else { return false }
        if owner.terminal.phase == .cancelled { return true }
        // The legacy goal continuation sender is still selection-dependent. Do not let a background
        // owner A borrow B's mode, model, project or follow-up route. A directly stopped A may still pause.
        return state.agentMode == owner.agentMode
            && owner.contextMode.canContinueFromSelectedChat(selectedSessionID: state.selectedSession?.id,
                                                              visibleSessionID: messageStore.currentSessionID)
    }

    /// - Input: original legacy goal terminal and its existing scoped internal-model store.
    /// - Output: a sticky lifetime, revoked after every observed owner or provider-list mismatch.
    /// - What: goal planner/reviewer/post-result guards share one captured owner.
    /// - Dependencies: exact goal owner predicate and existing review lifetime.
    @MainActor func legacyGoalReviewLifetime(_ owner: LegacyGoalReviewOwner) -> LegacyQualityReviewLifetime {
        if owner.terminal.phase == .cancelled {
            return LegacyQualityReviewLifetime { legacyGoalReviewOwnerIsCurrent(owner) }
        }
        let store = appState.environment.internalModels
        let models = store.models
        let routes = captureOwnedInternalReviewRoutes()
        return LegacyQualityReviewLifetime(internalRoutes: routes) {
            legacyGoalReviewOwnerIsCurrent(owner) && appState.environment.internalModels === store && store.models == models
                && ownedInternalReviewRoutesCurrent(routes)
        }
    }

    /// - Input: existing goal prompt, original exact review lifetime and existing retry round policy.
    /// - Output: same internal model verdict, or cancellation before/after any retired physical request.
    /// - What: do not use a process-global default or dispatch after the captured goal owner becomes invalid.
    /// - Dependencies: retained internal model Store and InternalModelRunner physical admission.
    @MainActor func completeLegacyGoalReview(_ messages: [DirectChatMessage], lifetime: LegacyQualityReviewLifetime,
        rounds: Int = InternalModelRunner.defaultRounds) async throws -> String {
        let store = appState.environment.internalModels
        let result = try await completeOwnedInternalReview(messages, store: store, lifetime: lifetime, rounds: rounds)
        guard lifetime.check() else { throw CancellationError() }
        return result
    }

    /// - Input: existing goal/subplan text and original current legacy owner lifetime.
    /// - Output: existing planner result or empty when retired, never a fallback created from stale owner.
    /// - What: bind the legacy planner's real internal POST without changing its ordinary fallback policy.
    /// - Dependencies: OrchestratorGoalPlanner and exact owner completion seam.
    @MainActor func planLegacyGoalSteps(request: String, language: AppLanguage,
        lifetime: LegacyQualityReviewLifetime) async -> [UserGoal.PlanItem] {
        guard lifetime.check() else { return [] }
        let plan = await OrchestratorGoalPlanner.planSteps(request: request, language: language, complete: { messages in
            try await completeLegacyGoalReview(messages, lifetime: lifetime)
        })
        return lifetime.check() ? plan : []
    }
}

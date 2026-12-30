import SwiftUI
import AppKit
import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// - Input: сессия оцениваемого ответа.
    /// - Output: политика повторов для проверки качества и оценки цели.
    /// - What: связывает кнопку немедленного повтора и обратный отсчёт с исходным чатом.
    /// - Dependencies: RetryNowSignal, publishProviderRetry.
    package func reviewRetries(sessionID: String?, turn: TurnPhaseCenter.Turn? = nil,
                               isCurrent: (@MainActor () -> Bool)? = nil) -> InternalReviewRetries {
        let phases = appState.environment.turnPhases
        let activeSignal: RetryNowSignal?
        if let sessionID, let turn, turn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true {
            activeSignal = phases.retrySignal(for: turn)
        } else {
            activeSignal = nil
        }
        // Reviews outside an active turn keep their private polling signal;
        // no other chat's visible button may interrupt them.
        return InternalReviewRetries(retryNow: activeSignal ?? RetryNowSignal()) { notice in
            await MainActor.run {
                guard isCurrent?() != false else { return }
                self.publishProviderRetry(notice, sessionID: sessionID)
            }
        }
    }

    /// - Input: сессия проверки.
    /// - Output: нет.
    /// - What: снимает статус ожидания, если новый ход ещё не начался.
    /// - Dependencies: GenerationLogStore.
    package func clearReviewStatus(sessionID: String?) {
        guard let sessionID, !appState.isStreaming else { return }
        appState.environment.console.store.setStatus(sessionID: sessionID, nil)
    }

    /// The existing post-terminal legacy reviewer, now bound to the exact
    /// completed attempt and saved owner. A physically dispatched task receipt
    /// controls its review; a typed follow-on remains a held host assessment.
    /// - Input: actual completion candidate, originally captured storage/mode and legacy review settings.
    /// - Output: true if the current chain continued or a retired/cancelled review must not run a second goal check.
    /// - What: never review an older success after failed send; deny stale dispatch, verdict and continuation.
    /// - Dependencies: exact terminal observation and AnswerQualityGateRunner.
    @MainActor @discardableResult
    func runAnswerQualityGate(sessionID: String?, request: String, depth: Int,
                                      goalVerifyDepth: Int = 0, completedTurn: TurnPhaseCenter.Turn?,
                                      predecessor: OrdinaryStoredHistoryScope?,
                                      contextMode: CompletedQualityReviewGuard.ContextModeReceipt?,
                                      agentMode: AgentMode, bridge: ObjectIdentifier,
                                      dispatchedGuidance: ChatCompletionCandidate.DispatchedGuidance? = nil) async -> Bool {
        guard depth < AnswerQualityGate.maxAutoContinues, let sessionID,
              !sessionID.isEmpty, let completedTurn, let predecessor, let contextMode,
              !appState.isStreaming else { return dispatchedGuidance != nil }
        let guidance: DispatchedTaskGuidanceReviewReceipt?
        switch dispatchedGuidance {
        case .retained(let receipt)?: guidance = receipt
        case .heldPoint(let receipt)?:
            // Point guidance deliberately holds its review until the distinct terminal proof is implemented.
            // A valid finished answer may sound completion, but Turn must not enter legacy goal verification.
            return !isCurrentHeldPointCompletion(receipt, turn: completedTurn, predecessor: predecessor,
                contextMode: contextMode, agentMode: agentMode, bridge: bridge, sessionID: sessionID)
        case .unavailable?: return true // Never silently downgrade a dispatched guided task.
        case nil: guidance = nil
        }
        let orchestrated = ContextModeLogic.runsDevilsAdvocate(contextMode.effectiveMode)
        // A captured standalone ordinary send has no project plan; preserve its zero-review policy.
        if let guidance, !orchestrated,
           (!guidance.mayUseProjectPlan || predecessor.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)) {
            return false
        }
        let owner = LegacyQualityReviewOwner(turn: completedTurn, predecessor: predecessor,
            contextMode: contextMode, agentMode: agentMode, bridge: bridge, dispatchedGuidance: guidance)
        guard let initial = legacyQualityReviewObservation(owner: owner, sessionID: sessionID, request: request) else {
            return guidance != nil
        }
        guard orchestrated || !AnswerQualityGate.planIsComplete(items: initial.planItems) else { return false }
        let noStopOrdered = NoStopOrderStore.isOrdered(sessionID: sessionID) || orchestrated
        let lifetime = LegacyQualityReviewLifetime {
            (NoStopOrderStore.isOrdered(sessionID: sessionID) || orchestrated) == noStopOrdered
                && legacyQualityReviewObservation(owner: owner, sessionID: sessionID, request: request)
                    .map { initial.matches($0) } == true
        }

        guard let outcome = await evaluateOwnedQualityReview(initial, sessionID: sessionID, depth: depth,
            noStopOrdered: noStopOrdered, orchestrated: orchestrated, lifetime: lifetime) else { return true }
        guard lifetime.check() else { return true }
        clearReviewStatus(sessionID: sessionID)
        let decision = legacyReviewPresentationDecision(outcome.decision, contextMode: contextMode)
        publishLegacyQualityReview(outcome, sessionID: sessionID, decision: decision)
        if case .continueTurn(let feedback) = decision, lifetime.check(),
           contextMode.canContinueFromSelectedChat(selectedSessionID: appState.selectedSession?.id,
                                                   visibleSessionID: messageStore.currentSessionID) {
            await sendDirectly(text: feedback, files: [], agentModeOverride: nil, sessionID: sessionID,
                qualityGateDepth: depth + 1, goalVerifyDepth: goalVerifyDepth,
                capturedPredecessor: predecessor, predecessorWasCaptured: true)
            return true
        }
        // A held background continuation must not trigger a second goal-verification send.
        if case .continueTurn = outcome.decision { return true }
        if case .hostReviewContinuation = outcome.decision { return true }
        return lifetime.retired
    }

    /// - Input: held dispatch witness, completed turn and original owner/scope/mode.
    /// - Output: whether this is still the exact completed Point/Orchestrator answer.
    /// - What: allow a legitimate completion without starting a misleading legacy review.
    /// - Dependencies: bound phase, stored scope and current answer guard.
    @MainActor private func isCurrentHeldPointCompletion(_ held: ChatCompletionCandidate.HeldPointGuidanceReview,
        turn: TurnPhaseCenter.Turn, predecessor: OrdinaryStoredHistoryScope,
        contextMode: CompletedQualityReviewGuard.ContextModeReceipt, agentMode: AgentMode,
        bridge: ObjectIdentifier, sessionID: String) -> Bool {
        let scope = held.scope
        guard scope.bridge == bridge, ObjectIdentifier(appState.databaseBridge) == bridge,
              scope.contextMode == contextMode.effectiveMode, scope.agentMode == agentMode,
              scope.storedOwner == predecessor.owner, scope.storage == predecessor.storage,
              turn.ordinaryWireAttemptID == held.attemptID,
              turn.sessionID.map({ Data($0.utf8) }) == scope.owner.sessionID,
              turn.assistantID.map({ Data($0.utf8) }) == held.assistantID,
              contextMode.remainsCurrent(sessionID: sessionID, database: appState.databaseBridge.db,
                  hasInternalModel: !appState.environment.internalModels.models.isEmpty),
              isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: sessionID)
        else { return false }
        return CompletedQualityReviewGuard.latestAnswer(sessionID: sessionID, completedTurn: turn,
            phases: appState.environment.turnPhases, messages: messageStore.messages(in: sessionID)) != nil
    }

    /// - Input: exact initial review observation, original session and retry/lifetime evidence.
    /// - Output: accepted review outcome, or nil when not current or unavailable.
    /// - What: same reviewer transport; captured path preserves typed authorship without a new human send.
    /// - Dependencies: AnswerQualityGateRunner, InternalModelRunner and lifetime revalidation.
    @MainActor private func evaluateOwnedQualityReview(_ initial: LegacyQualityReviewObservation, sessionID: String,
        depth: Int, noStopOrdered: Bool, orchestrated: Bool, lifetime: LegacyQualityReviewLifetime)
        async -> AnswerQualityGateRunner.Outcome? {
        let retries = reviewRetries(sessionID: sessionID, isCurrent: { lifetime.check() })
        let previousScore = QualityGateRoundStore.previousScore(sessionID: sessionID, depth: depth)
        let complete: ([DirectChatMessage]) async throws -> String = { messages in
            guard lifetime.check() else { throw CancellationError() }
            do {
                let text = try await InternalModelRunner.complete(messages: messages, rounds: 1,
                    admitDispatch: { @MainActor in lifetime.check() })
                guard lifetime.check() else { throw CancellationError() }
                return text
            } catch {
                guard lifetime.check() else { throw CancellationError() }
                throw error
            }
        }
        if let capture = initial.capturedReview {
            // check() re-observes all exact typed and legacy facts, and revokes permanently on mismatch.
            return await AnswerQualityGateRunner.evaluateCaptured(capture: capture, planItems: initial.planItems,
                current: { lifetime.check() ? capture : nil }, noStopOrdered: noStopOrdered,
                reviewWithoutPlan: orchestrated, previousScore: previousScore, retries: retries, complete: complete)
        }
        return await AnswerQualityGateRunner.evaluate(request: initial.effectiveRequest, answer: initial.answer,
            planItems: initial.planItems, noStopOrdered: noStopOrdered, reviewWithoutPlan: orchestrated,
            toolEvidence: initial.toolEvidence, alreadyDone: initial.alreadyDone, acceptance: initial.acceptance,
            previousScore: previousScore, retries: retries, complete: complete)
    }

    /// - Input: accepted current verdict and retained original context mode.
    /// - Output: held user decision if the selection-dependent sender no longer owns the original route.
    /// - What: preserve the background review, never submit its continuation via a different selected chat.
    /// - Dependencies: exact retained selection check and localized user notice.
    @MainActor private func legacyReviewPresentationDecision(_ decision: QualityGateDecision,
        contextMode: CompletedQualityReviewGuard.ContextModeReceipt) -> QualityGateDecision {
        if case .continueTurn = decision,
           !contextMode.canContinueFromSelectedChat(selectedSessionID: appState.selectedSession?.id,
                                                   visibleSessionID: messageStore.currentSessionID) {
            return .askUser(reason: LocalizationRuntime.t(
                "Automatic continuation was not sent. Return to the original chat.", language: appState.appLanguage))
        }
        return decision
    }

    /// - Input: accepted current legacy verdict and its exact target chat.
    /// - Output: honest status note only; no model execution.
    /// - What: update score and append synchronously after the owner's final check.
    /// - Dependencies: AnswerQualityGate, MessageStore.
    @MainActor private func publishLegacyQualityReview(_ outcome: AnswerQualityGateRunner.Outcome, sessionID: String,
                                                       decision: QualityGateDecision) {
        if outcome.localModelUnavailable {
            let note = AnswerQualityGate.localModelUnavailableNote()
            appState.environment.console.store.log(sessionID: sessionID, note)
            messageStore.append(Message(id: UUID().uuidString, role: .system, content: note,
                isStreaming: false), to: sessionID)
        }
        if let verdict = outcome.verdict {
            QualityGateRoundStore.record(score: verdict.score, sessionID: sessionID)
            let note = AnswerQualityGate.note(for: verdict, decision: decision)
            messageStore.append(Message(id: UUID().uuidString, role: .system, content: note,
                isStreaming: false), to: sessionID)
        }
    }
}

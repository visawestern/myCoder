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
    /// completed attempt and saved owner. This does not activate task-guidance
    /// follow-ons: those require their separately retained authored receipt.
    /// - Input: actual completion candidate, originally captured storage/mode and legacy review settings.
    /// - Output: true if the current chain continued or a retired/cancelled review must not run a second goal check.
    /// - What: never review an older success after failed send; deny stale dispatch, verdict and continuation.
    /// - Dependencies: exact terminal observation and AnswerQualityGateRunner.
    @MainActor @discardableResult
    package func runAnswerQualityGate(sessionID: String?, request: String, depth: Int,
                                      goalVerifyDepth: Int = 0, completedTurn: TurnPhaseCenter.Turn?,
                                      predecessor: OrdinaryStoredHistoryScope?,
                                      contextMode: CompletedQualityReviewGuard.ContextModeReceipt?,
                                      agentMode: AgentMode, bridge: ObjectIdentifier) async -> Bool {
        guard depth < AnswerQualityGate.maxAutoContinues, let sessionID,
              !sessionID.isEmpty, let completedTurn, let predecessor, let contextMode,
              !appState.isStreaming else { return false }
        let owner = LegacyQualityReviewOwner(turn: completedTurn, predecessor: predecessor,
            contextMode: contextMode, agentMode: agentMode, bridge: bridge)
        guard let initial = legacyQualityReviewObservation(owner: owner, sessionID: sessionID, request: request) else {
            return false
        }
        let orchestrated = ContextModeLogic.runsDevilsAdvocate(contextMode.effectiveMode)
        guard orchestrated || !AnswerQualityGate.planIsComplete(items: initial.planItems) else { return false }
        let noStopOrdered = NoStopOrderStore.isOrdered(sessionID: sessionID) || orchestrated
        let lifetime = LegacyQualityReviewLifetime {
            (NoStopOrderStore.isOrdered(sessionID: sessionID) || orchestrated) == noStopOrdered
                && legacyQualityReviewObservation(owner: owner, sessionID: sessionID, request: request)
                    .map { initial.matches($0) } == true
        }

        let outcome = await AnswerQualityGateRunner.evaluate(request: initial.effectiveRequest, answer: initial.answer,
            planItems: initial.planItems, noStopOrdered: noStopOrdered, reviewWithoutPlan: orchestrated,
            toolEvidence: initial.toolEvidence, alreadyDone: initial.alreadyDone, acceptance: initial.acceptance,
            previousScore: QualityGateRoundStore.previousScore(sessionID: sessionID, depth: depth),
            retries: reviewRetries(sessionID: sessionID, isCurrent: { lifetime.check() }), complete: { messages in
                guard lifetime.check() else { throw CancellationError() }
                let text: String
                do {
                    text = try await InternalModelRunner.complete(messages: messages, rounds: 1,
                        admitDispatch: { @MainActor in lifetime.check() })
                }
                catch {
                    guard lifetime.check() else { throw CancellationError() }
                    throw error
                }
                guard lifetime.check() else { throw CancellationError() }
                return text
            })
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
        return lifetime.retired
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

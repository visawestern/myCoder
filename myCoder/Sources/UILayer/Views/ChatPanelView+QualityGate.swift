import SwiftUI
import AppKit
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Paired physical completion seam for isolated mounted review fixtures.
struct OwnedQualityReviewTransport {
    let routeResolver: InternalModelRunner.RouteResolver
    let completer: InternalModelRunner.Completer
}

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
                                      dispatchedGuidance: ChatCompletionCandidate.DispatchedGuidance? = nil,
                                      reviewTransport: OwnedQualityReviewTransport? = nil) async -> Bool {
        guard depth < AnswerQualityGate.maxAutoContinues, let sessionID,
              !sessionID.isEmpty, let completedTurn, let predecessor, let contextMode,
              !appState.isStreaming else { return dispatchedGuidance != nil }
        let guidance: RetainedTaskGuidanceReviewReceipt?
        switch dispatchedGuidance {
        case .retained(let receipt)?: guidance = receipt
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
        let reviewStore = appState.environment.internalModels
        let capturedReviewModels = reviewStore.models
        let internalRoutes = reviewTransport == nil ? captureOwnedInternalReviewRoutes() : nil
        guard reviewTransport != nil || internalRoutes != nil else { return true }
        let lifetime = LegacyQualityReviewLifetime(internalRoutes: internalRoutes) {
            (NoStopOrderStore.isOrdered(sessionID: sessionID) || orchestrated) == noStopOrdered
                && appState.environment.internalModels === reviewStore && reviewStore.models == capturedReviewModels
                && legacyQualityReviewObservation(owner: owner, sessionID: sessionID, request: request)
                    .map { initial.matches($0) } == true
                && (reviewTransport != nil || ownedInternalReviewRoutesCurrent(internalRoutes))
        }

        guard let outcome = await evaluateOwnedQualityReview(initial, sessionID: sessionID, depth: depth,
            noStopOrdered: noStopOrdered, orchestrated: orchestrated, lifetime: lifetime,
            reviewStore: reviewStore, reviewTransport: reviewTransport) else { return true }
        return await settleQualityReview(outcome, owner: owner, initial: initial, lifetime: lifetime,
            depth: depth, goalVerifyDepth: goalVerifyDepth)
    }

    /// - Input: actual current reviewer outcome and retained original owner/lifetime.
    /// - Output: whether the chain must be held or a legitimate legacy continuation was submitted.
    /// - What: recheck observable status callbacks; typed verdicts commit strictly before feed publication.
    /// - Dependencies: exact typed note writer and existing uncaptured legacy continuation.
    @MainActor private func settleQualityReview(_ outcome: AnswerQualityGateRunner.Outcome,
        owner: LegacyQualityReviewOwner, initial: LegacyQualityReviewObservation, lifetime: LegacyQualityReviewLifetime,
        depth: Int, goalVerifyDepth: Int) async -> Bool {
        guard let sessionID = owner.turn.sessionID, lifetime.check() else { return true }
        clearReviewStatus(sessionID: sessionID)
        // This observable status change can synchronously change the chat, plan or exact row.
        guard lifetime.check() else { return true }
        let decision = legacyReviewPresentationDecision(outcome.decision, contextMode: owner.contextMode)
        if owner.dispatchedGuidance != nil {
            guard publishOwnedTaskGuidanceReview(outcome, decision: decision, owner: owner,
                initial: initial, lifetime: lifetime) else { return true }
            // A typed review may hold a host follow-up, never invoke the legacy human-shaped sender.
            if case .hostReviewContinuation = decision { return true }
            if case .continueTurn = decision { return true }
            return false
        }
        publishLegacyQualityReview(outcome, sessionID: sessionID, decision: decision)
        if case .continueTurn(let feedback) = decision, lifetime.check(),
           owner.contextMode.canContinueFromSelectedChat(selectedSessionID: appState.selectedSession?.id,
                                                   visibleSessionID: messageStore.currentSessionID) {
            await sendDirectly(text: feedback, files: [], agentModeOverride: nil, sessionID: sessionID,
                qualityGateDepth: depth + 1, goalVerifyDepth: goalVerifyDepth,
                capturedPredecessor: owner.predecessor, predecessorWasCaptured: true)
            return true
        }
        if case .continueTurn = decision { return true }
        if case .hostReviewContinuation = decision { return true }
        return lifetime.retired
    }

    /// - Input: exact initial review observation, original session and retry/lifetime evidence.
    /// - Output: accepted review outcome, or nil when not current or unavailable.
    /// - What: same reviewer transport; captured path preserves typed authorship without a new human send.
    /// - Dependencies: AnswerQualityGateRunner, InternalModelRunner and lifetime revalidation.
    @MainActor private func evaluateOwnedQualityReview(_ initial: LegacyQualityReviewObservation, sessionID: String,
        depth: Int, noStopOrdered: Bool, orchestrated: Bool, lifetime: LegacyQualityReviewLifetime,
        reviewStore: InternalModelStore, reviewTransport: OwnedQualityReviewTransport?)
        async -> AnswerQualityGateRunner.Outcome? {
        let retries = reviewRetries(sessionID: sessionID, isCurrent: { lifetime.check() })
        let previousScore = QualityGateRoundStore.previousScore(sessionID: sessionID, depth: depth)
        let complete: ([DirectChatMessage]) async throws -> String = { messages in
            guard lifetime.check() else { throw CancellationError() }
            do {
                let text: String
                if let reviewTransport {
                    text = try await InternalModelRunner.complete(messages: messages, store: reviewStore, rounds: 1,
                        completer: reviewTransport.completer, routeResolver: reviewTransport.routeResolver,
                        admitDispatch: { @MainActor in lifetime.check() })
                } else {
                    text = try await completeOwnedInternalReview(messages, store: reviewStore, lifetime: lifetime, rounds: 1)
                }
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

    /// - Input: original typed completion and its actual outcome, exact owner/lifetime and original evidence.
    /// - Output: true only when the note is committed and still safely current for publication.
    /// - What: bracket a fresh exact proof with the unchanged DB write epoch, then commit in its actual transaction.
    ///   Never let status/feed notifications write an outdated verdict via the generic append.
    /// - Dependencies: retained DatabaseBridge, typed terminal observation and guarded feed publication.
    @MainActor private func publishOwnedTaskGuidanceReview(_ outcome: AnswerQualityGateRunner.Outcome,
        decision: QualityGateDecision, owner: LegacyQualityReviewOwner, initial: LegacyQualityReviewObservation,
        lifetime: LegacyQualityReviewLifetime) -> Bool {
        var notes: [String] = []
        if outcome.localModelUnavailable { notes.append(AnswerQualityGate.localModelUnavailableNote()) }
        if let verdict = outcome.verdict { notes.append(AnswerQualityGate.note(for: verdict, decision: decision)) }
        guard !notes.isEmpty else { return lifetime.check() }
        let bridge = appState.databaseBridge
        guard let captured = initial.capturedReview, let receipt = owner.dispatchedGuidance,
              let assistantID = owner.turn.assistantID,
              let humanID = String(data: receipt.humanID, encoding: .utf8), !humanID.isEmpty,
              ObjectIdentifier(bridge) == owner.bridge else { return false }
        let message = Message(id: UUID().uuidString, role: .system, content: notes.joined(separator: "\n"), isFinished: true)
        let committed: CommittedTaskGuidanceReviewNote
        do {
            let before = try bridge.db.captureTaskGuidanceReviewPublication(scope: owner.predecessor, projectRoot: initial.projectRoot)
            guard lifetime.check() else { return false }
            let after = try bridge.db.captureTaskGuidanceReviewPublication(scope: owner.predecessor, projectRoot: initial.projectRoot)
            guard before == after else { return false }
            committed = try bridge.commitTaskGuidanceReviewNote(stamp: before, humanID: humanID,
                humanText: captured.latestHumanPrompt, assistantID: assistantID, answer: captured.answer,
                noteID: message.id, note: message.content)
        } catch { return false }
        // Intentional note DML changes the prior write-epoch receipt. Only the original completed phase
        // and actual committed newest note may now authorize the local feed, never a new provider call.
        let phases = appState.environment.turnPhases
        let phaseCurrent: @MainActor () -> Bool = {
            guard !Task.isCancelled, ObjectIdentifier(appState.databaseBridge) == owner.bridge,
                  appState.agentMode == owner.agentMode,
                  owner.contextMode.remainsCurrent(sessionID: committed.owner.sessionID, database: bridge.db,
                    hasInternalModel: !appState.environment.internalModels.models.isEmpty),
                  phases.turn(for: owner.turn.sessionID) == owner.turn,
                  phases.phase(for: owner.turn.sessionID) == .finished,
                  let visible = CompletedQualityReviewGuard.latestAnswer(sessionID: committed.owner.sessionID,
                    completedTurn: owner.turn, phases: phases, messages: messageStore.messages(in: committed.owner.sessionID))
            else { return false }
            return visible.content.utf8.elementsEqual(captured.answer.utf8)
        }
        guard phaseCurrent(), messageStore.publishCommittedTaskGuidanceReviewNote(message, receipt: committed,
            ownerCurrent: phaseCurrent), phaseCurrent() else { return false }
        if let verdict = outcome.verdict { QualityGateRoundStore.record(score: verdict.score, sessionID: committed.owner.sessionID) }
        if outcome.localModelUnavailable {
            appState.environment.console.store.log(sessionID: committed.owner.sessionID, message.content)
        }
        return phaseCurrent()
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

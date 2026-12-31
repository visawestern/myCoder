import SwiftUI
import AppKit

import MyCoderServices

extension ChatPanelView {
    /// - Input: prepared immutable route, captured turn, exact content and presentation timing.
    /// - Output: true for the original ACP route, false only for another original transport.
    /// - What: never retarget an admitted external request from the current provider picker.
    /// - Dependencies: CapturedACPSource, runExternalAgentTurn, DirectRequestDispatch.
    package func runACPDirectTurn(prepared: DirectSendPreparationResult,
        turn: TurnPhaseCenter.Turn, modelText: String, files: [FileInfo], images: [ClipboardImage],
        text: String, userTimeline: TurnTimeline, session: URLSession? = nil) async throws -> Bool {
        guard prepared.capturedRoute.route == .acp else { return false }
        guard let source = prepared.capturedACPSource, let bridgeID = prepared.capturedACPBridgeID,
              source.providerID.utf8.elementsEqual(prepared.capturedRoute.providerID.utf8),
              source.model.utf8.elementsEqual(prepared.capturedModelID.utf8),
              turn.assistantID?.utf8.elementsEqual(prepared.assistantID.utf8) == true,
              turn.sessionID.map({ Data($0.utf8) }) == prepared.sendSessionID.map({ Data($0.utf8) })
        else { throw DirectRouteInvalidated() }
        let assistantID = prepared.assistantID
        let retrySessionID = turn.sessionID
        let predecessor = prepared.ordinaryPredecessorScope
        let phases = appState.environment.turnPhases
        let retrySignal = phases.retrySignal(for: turn)
        let authorize: DirectRequestDispatch.Authorization = {
            try Task.checkCancellation()
            guard phases.isActive(turn), self.appState.environment.turnPhases === phases else {
                throw CancellationError()
            }
            guard ObjectIdentifier(self.appState.databaseBridge) == bridgeID,
                  self.isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: retrySessionID) else {
                throw DirectRouteInvalidated()
            }
            try source.validate(custom: self.appState.customProviders,
                local: LocalProviderLogic.load(defaults: self.appState.defaults))
        }
        try authorize()
        let acpMessages = buildACPMessages(text: modelText, files: files, images: images)
        let result: (reply: ExternalAgentReply, state: DirectTurnEngineState)
        do {
            result = try await runExternalAgentTurn(assistantID: assistantID, sessionID: retrySessionID,
                turn: turn, model: source.model, userTimeline: userTimeline, authorizeDispatch: authorize) {
                    try await source.reply(messages: acpMessages, retryNow: retrySignal,
                        authorizeDispatch: authorize, session: session,
                        onRetry: { notice in
                            await MainActor.run {
                                self.publishCapturedACPRetry(notice, sessionID: retrySessionID, authorize: authorize)
                            }
                        })
                }
            userTimeline.beginDelivery()
            try authorize()
            let committed = finishCapturedACPReply(result.reply, engineState: result.state,
                turn: turn, assistantID: assistantID, text: text)
            await recordDirectTiming(userTimeline, sessionID: retrySessionID, completed: committed)
            return true
        } catch {
            await recordDirectTiming(userTimeline, sessionID: retrySessionID, completed: false)
            throw error
        }
    }

    /// - Input: retry notice, original chat and its live authorization.
    /// - Output: retry status only for this still-current attempt.
    /// - What: no stale countdown or console line may overwrite a successor after Stop.
    /// - Dependencies: publishProviderRetry and the same physical route/owner guard.
    @MainActor private func publishCapturedACPRetry(_ notice: RetryNotice, sessionID: String?,
        authorize: DirectRequestDispatch.Authorization) {
        do { try authorize() } catch { return }
        publishProviderRetry(notice, sessionID: sessionID)
    }

    /// - Input: authorized external response, exact attempt and original request text.
    /// - Output: whether the existing terminal owner accepted its reply.
    /// - What: preserve the terminal write, notification and successor-safe presentation cleanup.
    /// - Dependencies: MessageStore.deliverTerminalAssistantReply and existing completion behavior.
    @MainActor private func finishCapturedACPReply(_ reply: ExternalAgentReply,
        engineState: DirectTurnEngineState, turn: TurnPhaseCenter.Turn, assistantID: String, text: String) -> Bool {
        let phases = self.appState.environment.turnPhases
        let appliedReply = self.messageStore.deliverTerminalAssistantReply(
            for: turn, phases: phases, finish: { self.appState.endGeneration($0) }
        ) { msg in
            msg.content = reply.text
            // Итоговые части без reasoning: он хранится отдельным полем.
            msg.parts = self.mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                timeline: engineState.timelineParts, answer: reply.text))
            msg.reasoning = reply.reasoning ?? ""
            msg.usage = reply.usage
        }
        // A terminal observer can synchronously start another attempt.
        // Cleanup for the old one must not clear the successor's presentation.
        guard phases.turn(for: turn.sessionID, assistantID: turn.assistantID) == turn,
              !phases.isActive(turn) else { return appliedReply }
        if self.currentAssistantTurn == turn {
            self.streamingText = ""
            self.currentAssistantMessageID = nil
            self.currentAssistantTurn = nil
            self.appState.isLoading = false
        }
        // Preserve the partial answer without announcing a completed task.
        guard appliedReply, !reply.wasCutByOutputLimit else { return appliedReply }
        // No session for ACP — task complete is still useful
        self.appState.notificationService.taskCompleted(
            sessionTitle: String(text.prefix(50)),
            sessionID: assistantID
        )
        // Успешный ответ ACP — звук завершения, если нет работающей
        // цели (запрос 2026-11-13).
        self.recordCompletion(turn)
        return appliedReply
    }
}

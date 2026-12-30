import SwiftUI
import AppKit

import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension ChatPanelView {
    /// - Input: actual engine failure and the original attempt, never a selected chat.
    /// - Output: updates only the same owned partial/retry state.
    /// - What: the production catch and installed-state fixture share this exact delivery path.
    /// - Dependencies: MessageStore, DirectTurnEngineState, TurnPhaseCenter.
    @MainActor
    package func settleOpenAIDirectFailure(
        _ error: Error, cancelled: Bool, for turn: TurnPhaseCenter.Turn, finishesTurn: Bool,
        engineState: DirectTurnEngineState, usageRecorder: DirectAttemptUsageRecorder?,
        isOrdinaryHistory: Bool = false
    ) {
        let terminal: TurnPhase = cancelled ? .cancelled : .failed(reason: error.localizedDescription)
        guard self.appState.environment.turnPhases.isActive(turn) else { return }
        let closesTurn = finishesTurn || cancelled
        if cancelled {
            settleCancelledOpenAIDirectReply(for: turn, engineState: engineState, usageRecorder: usageRecorder)
        } else if error is DirectStreamPartialReplyInterrupted {
            _ = self.commitOpenAIDirectReply(for: turn, terminal: closesTurn ? terminal : nil) { msg in
                usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
                MessageResponseMergeLogic.finalizeInterruptedTransportReply(
                    &msg, finalText: engineState.finalText, reasoning: engineState.reasoningChunks.joined(),
                    timeline: engineState.timelineParts, usage: engineState.finalUsage,
                    rawEvents: engineState.allRawEvents, failureNotice: error.localizedDescription,
                    reasoningStartedAt: engineState.reasoningStartedAt, finishedAt: Date())
            }
        } else {
            _ = self.commitOpenAIDirectReply(for: turn, terminal: closesTurn ? terminal : nil) { msg in
                usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
                if isOrdinaryHistory {
                    // A generic failed ordinary ledger terminal is not an interruption.
                    msg.content = "Local model error: \(error.localizedDescription)"
                    msg.isFinished = true
                    msg.setStreaming(false)
                } else {
                    ProjectContinuationEvidence.recordTransportFailure(
                        &msg, finalText: engineState.finalText, timeline: engineState.timelineParts,
                        reasoning: DirectChatClient.mergedReasoning(engineState.reasoningChunks),
                        reasoningStartedAt: engineState.reasoningStartedAt,
                        hostFailure: "Local model error: \(error.localizedDescription)",
                        reasoningOnlyPlaceholder: L.t(AppLocalizationKey.locGenerationStopped))
                }
            }
        }
        if closesTurn { self.clearOpenAIDirectPresentation(for: turn) }
    }

    /// - Input: the cancelled exact turn and its already collected state.
    /// - Output: the same owner's partial stopped reply.
    /// - What: resolve pending tool rows and persist partial reasoning/text before terminal notification.
    /// - Dependencies: DirectTurnEngineState, MessageResponseMergeLogic and exact reply delivery.
    @MainActor
    private func settleCancelledOpenAIDirectReply(
        for turn: TurnPhaseCenter.Turn, engineState: DirectTurnEngineState,
        usageRecorder: DirectAttemptUsageRecorder?
    ) {
        // Keep the owner's partial reply and finish its pending tool
        // rows before notifying terminal observers of this attempt.
        let unfinished = engineState.startedCalls.keys.filter {
            !engineState.finishedCalls.contains($0)
        }
        for callID in unfinished {
            engineState.timelineParts = localToolParts(
                engineState.timelineParts,
                settingResult: ToolCallSkipReason.cancelled.text,
                callID: callID)
        }
        let buffer = self.currentAssistantTurn == turn ? self.streamingText : ""
        _ = self.commitOpenAIDirectReply(for: turn, terminal: .cancelled) { msg in
            usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
            if let reasoning = DirectChatClient.mergedReasoning(engineState.reasoningChunks) {
                msg.reasoning = reasoning
                msg.reasoningEndedAt = Date()
            }
            let parts = self.mergedDisplayParts(existing: msg.parts, into: engineState.timelineParts)
            MessageResponseMergeLogic.finalizeStoppedResponse(
                &msg, streamingText: buffer, finalText: engineState.finalText,
                placeholder: L.t(AppLocalizationKey.locGenerationStopped), replacementParts: parts)
        }
    }

    /// - Input: captured turn, optional terminal phase and reply fields.
    /// - Output: the current attempt's successful row delivery receipt.
    /// - What: commits the exact assistant before publishing a terminal phase;
    ///   a per-role writer without a terminal phase leaves the parent active.
    /// - Dependencies: MessageStore, AppState.endGeneration.
    @MainActor
    func commitOpenAIDirectReply(
        for turn: TurnPhaseCenter.Turn, terminal: TurnPhase?, fill: (inout Message) -> Void
    ) -> Bool {
        let phases = appState.environment.turnPhases
        if let terminal {
            let delivered = messageStore.deliverTerminalAssistantReply(
                for: turn, phases: phases, ordinaryTerminal: phases.committedOrdinaryTerminalState(for: turn),
                finish: {
                    let effective: TurnPhase = terminal == .finished && !messageStore.ordinaryTerminalPresentationSaved($0)
                        ? .failed(reason: L.t("Some message changes were not saved. Copy important text before closing the chat."))
                        : terminal
                    return appState.endGeneration($0, phase: effective)
                }, fill: fill)
            if delivered { ChatCompletionCandidate.current?.observeGoalSettlement(turn, phases: phases) }
            return delivered
        }
        return messageStore.updateLiveAssistantReply(for: turn, phases: phases, fill: fill)
    }

    /// - Input: the turn which attempted terminal delivery.
    /// - Output: none; clears only the matching panel buffer.
    /// - What: a terminal observer may synchronously install a same-row retry.
    ///   Its turn identity, text and loading state must not be cleared here.
    /// - Dependencies: TurnPhaseCenter, currentAssistantTurn.
    @MainActor
    func clearOpenAIDirectPresentation(for turn: TurnPhaseCenter.Turn) {
        let phases = appState.environment.turnPhases
        guard currentAssistantTurn == turn, phases.turn(for: turn.sessionID) == turn,
              !phases.isActive(turn) else { return }
        streamingText = ""
        currentAssistantMessageID = nil
        currentAssistantTurn = nil
        appState.isLoading = false
    }
}

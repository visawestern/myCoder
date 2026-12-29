import SwiftUI
import MyCoderServices

extension ChatPanelView {
    /// - Input: exact active turn whose captured routing mode was invalidated.
    /// - Output: no provider dispatch and a terminal failure on the owning row.
    /// - What: keeps host route failures separate from ordinary history and clears only that same visible turn.
    /// - Dependencies: MessageStore, TurnPhaseCenter and localized failure copy.
    @MainActor
    func rejectChangedDirectRoute(for turn: TurnPhaseCenter.Turn) {
        let reason = OrdinaryHistoryFailureCopy.routeChanged(appState.appLanguage)
        _ = messageStore.deliverTerminalAssistantReply(for: turn, phases: appState.environment.turnPhases,
            finish: { appState.endGeneration($0, phase: .failed(reason: reason)) }) { row in
                row.content = reason
            }
        if currentAssistantTurn == turn, !appState.environment.turnPhases.isActive(turn) {
            currentAssistantTurn = nil
            currentAssistantMessageID = nil
            appState.isLoading = false
            streamingText = ""
        }
    }
}

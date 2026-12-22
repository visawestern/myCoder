import SwiftUI
import MyCoderCore
import MyCoderServices

/// Nested retries and quality-gate continuations each own their candidate.
@MainActor
final class ChatCompletionCandidate {
    @TaskLocal static var current: ChatCompletionCandidate?
    var turn: TurnPhaseCenter.Turn?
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

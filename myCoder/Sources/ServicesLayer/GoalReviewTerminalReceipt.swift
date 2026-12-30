import Foundation
import MyCoderCore

/// Non-authorizing marker of this send's actual persisted terminal callback.
/// Failed or stopped rows can trigger only their existing local/retry goal policy;
/// they can never become evidence of a successful earlier answer.
package struct GoalReviewTerminalReceipt: Sendable, Equatable {
    package let turn: TurnPhaseCenter.Turn
    package let phase: TurnPhase

    /// - Input: actual same-turn committed terminal and phase center.
    /// - Output: its exact successful, failed or stopped marker; never an unfinished or retired turn.
    /// - What: retain a terminal only from its caller's true commit, not from a previously selected row.
    /// - Dependencies: TurnPhaseCenter exact nonce and actual terminal state.
    @MainActor package static func capture(_ turn: TurnPhaseCenter.Turn,
                                           phases: TurnPhaseCenter) -> Self? {
        guard let session = turn.sessionID, !session.isEmpty, let assistant = turn.assistantID,
              !assistant.isEmpty, phases.turn(for: session) == turn,
              let phase = phases.phase(for: session) else { return nil }
        switch phase {
        case .finished, .failed, .cancelled: return .init(turn: turn, phase: phase)
        default: return nil
        }
    }

    /// - Input: exact originally saved chat, current phase center and that chat's actual loaded rows.
    /// - Output: only the same terminal assistant with no newer authored turn, or nil.
    /// - What: preserve real Stop/error policy without borrowing an old answer or another selected chat.
    /// - Dependencies: CompletedQualityReviewGuard, terminal nonce and exact UTF-8 row identifiers.
    @MainActor package func currentRow(sessionID: String, phases: TurnPhaseCenter,
                                        messages: [Message]) -> Message? {
        guard turn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              phases.turn(for: sessionID) == turn, phases.phase(for: sessionID) == phase,
              let assistant = turn.assistantID,
              let index = messages.lastIndex(where: { $0.role == .assistant }),
              !messages.dropFirst(index + 1).contains(where: { $0.role == .user }),
              messages[index].id.utf8.elementsEqual(assistant.utf8),
              messages[index].isFinished, !messages[index].isStreaming,
              !messages[index].content.isEmpty else { return nil }
        if phase == .finished {
            return CompletedQualityReviewGuard.latestAnswer(sessionID: sessionID, completedTurn: turn,
                phases: phases, messages: messages)
        }
        return messages[index]
    }
}

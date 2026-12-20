import Observation

import MyCoderCore

/// Display-only identity of the captured primary and last accepted direct answer.
/// No endpoint, credentials, transport or retry state is stored here.
@MainActor
@Observable
package final class DirectRotationPresentation {
    private struct Entry {
        let turn: TurnPhaseCenter.Turn
        let primary: ModelAssignment
    }

    private struct CompletedAnswer {
        let turn: TurnPhaseCenter.Turn
        let assignment: ModelAssignment
    }

    private static let completedChatLimit = 128
    private var entries: [String?: Entry] = [:]
    private var completed: [String: CompletedAnswer] = [:]
    @ObservationIgnored private var completionOrder: [String] = []

    package init() {}

    /// - Input: provider and model identifiers, captured turn, phase center.
    /// - Output: none.
    /// - What: makes the active turn's original primary visible in this chat.
    /// - Dependencies: TurnPhaseCenter, ModelAssignment.
    package func capture(providerID: String, modelID: String, turn: TurnPhaseCenter.Turn,
                         phases: TurnPhaseCenter) {
        guard phases.isActive(turn) else { return }
        let primary = ModelAssignment(providerID: providerID, modelID: modelID)
        guard primary.isComplete else { return }
        entries[turn.sessionID] = Entry(turn: turn, primary: primary)
    }

    /// - Input: the finished transport's turn identity.
    /// - Output: none.
    /// - What: an old transport cannot erase a newer attempt in the same chat.
    /// - Dependencies: TurnPhaseCenter.Turn.
    package func release(turn: TurnPhaseCenter.Turn) {
        guard entries[turn.sessionID]?.turn == turn else { return }
        entries[turn.sessionID] = nil
    }

    /// - Input: successful winner, bound-row write receipt, and completed turn.
    /// - Output: none.
    /// - What: records an accepted direct reply in its own chat; never infers
    ///   the last answer from the globally shared cooldown state.
    /// - Dependencies: TurnPhaseCenter, ModelAssignment.
    package func recordCompleted(_ assignment: ModelAssignment, for turn: TurnPhaseCenter.Turn,
                                 didWriteOwnAssistant: Bool, phases: TurnPhaseCenter) {
        guard didWriteOwnAssistant, assignment.isComplete,
              let sessionID = turn.sessionID, !sessionID.isEmpty, turn.assistantID != nil,
              entries[sessionID]?.turn == turn, completed[sessionID]?.turn != turn,
              phases.turn(for: sessionID) == turn, phases.phase(for: sessionID) == .finished else { return }
        completed[sessionID] = CompletedAnswer(turn: turn, assignment: assignment)
        completionOrder.removeAll { $0 == sessionID }
        completionOrder.append(sessionID)
        if completionOrder.count > Self.completedChatLimit {
            completed.removeValue(forKey: completionOrder.removeFirst())
        }
    }

    /// - Input: displayed chat id.
    /// - Output: its most recent confirmed direct model, or nil with no evidence.
    /// - What: never falls back to another chat or to the composer's selection.
    /// - Dependencies: completed history.
    package func lastCompletedAnswer(for sessionID: String?) -> ModelAssignment? {
        guard let sessionID else { return nil }
        return completed[sessionID]?.assignment
    }

    /// - Input: displayed chat and phase center.
    /// - Output: the active captured primary in that chat, when available.
    /// - What: Stop and replacing a turn hide stale display state immediately.
    /// - Dependencies: TurnPhaseCenter.
    package func primary(for sessionID: String?, phases: TurnPhaseCenter) -> ModelAssignment? {
        guard let entry = entries[sessionID], phases.isActive(entry.turn) else { return nil }
        return entry.primary
    }
}

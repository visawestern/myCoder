import Observation

import MyCoderCore

/// Display-only identity of the captured primary of an API turn.
/// No endpoint, credentials, transport or retry state is stored here.
@MainActor
@Observable
package final class DirectRotationPresentation {
    private struct Entry {
        let turn: TurnPhaseCenter.Turn
        let primary: ModelAssignment
    }

    private var entries: [String?: Entry] = [:]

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

    /// - Input: displayed chat and phase center.
    /// - Output: the active captured primary in that chat, when available.
    /// - What: Stop and replacing a turn hide stale display state immediately.
    /// - Dependencies: TurnPhaseCenter.
    package func primary(for sessionID: String?, phases: TurnPhaseCenter) -> ModelAssignment? {
        guard let entry = entries[sessionID], phases.isActive(entry.turn) else { return nil }
        return entry.primary
    }
}

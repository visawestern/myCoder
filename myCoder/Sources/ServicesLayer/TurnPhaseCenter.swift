import Foundation
import Observation

import MyCoderCore

/// Owns each live local turn and its machine. A session is a display scope,
/// not a callback identity: an old transport cannot mutate a later attempt
/// even when both write to the same assistant row.
@MainActor
@Observable
package final class TurnPhaseCenter {
    package struct Turn: Equatable, Sendable {
        package let sessionID: String?
        package let assistantID: String?
        fileprivate let nonce: UUID
    }

    @Observable
    fileprivate final class PhaseObservation {
        var revision: UInt = 0
    }

    private struct Entry {
        let turn: Turn
        var machine: TurnPhaseMachine
        let observation: PhaseObservation
        var onTerminal: (@MainActor (TurnPhase) -> Void)?
    }

    @ObservationIgnored private var entries: [String: Entry] = [:]
    private var addedScopeRevision: UInt = 0
    private var activityRevision: UInt = 0

    package init() {}

    /// - Input: captured session and assistant message ids.
    /// - Output: unique identity of the preparing attempt.
    /// - What: starts a fresh machine, replacing any previous attempt in this scope.
    /// - Dependencies: `TurnPhaseMachine`.
    package func begin(sessionID: String?, assistantID: String?, continuing previousTurn: Turn? = nil) -> Turn {
        let turn = Turn(sessionID: sessionID, assistantID: assistantID, nonce: UUID())
        var machine = TurnPhaseMachine()
        machine.move(to: .preparing)
        let scope = sessionID ?? ""
        let previous = entries[scope]
        let observation = previous?.observation ?? PhaseObservation()
        let carriesReceipt = previousTurn != nil && previous?.turn == previousTurn
        store(Entry(turn: turn, machine: machine, observation: observation,
                    onTerminal: carriesReceipt ? previous?.onTerminal : nil), for: scope)
        if !carriesReceipt { previous?.onTerminal?(.cancelled) }
        return turn
    }

    /// - Input: captured attempt and private diagnostic observer.
    /// - Output: whether the observer is bound to this exact live attempt.
    /// - What: does not change phases or notify view observers.
    /// - Dependencies: isActive.
    @discardableResult
    package func observeTerminal(for turn: Turn, _ observer: @escaping @MainActor (TurnPhase) -> Void) -> Bool {
        let scope = turn.sessionID ?? ""
        guard isActive(turn), entries[scope]?.onTerminal == nil else { return false }
        entries[scope]?.onTerminal = observer
        return true
    }

    /// - Input: captured scope and optionally its assistant message id.
    /// - Output: the current attempt, including its terminal result, or nil.
    /// - What: resolves a local UI action to its own attempt without using the selected chat.
    /// - Dependencies: none.
    package func turn(for sessionID: String?, assistantID: String? = nil) -> Turn? {
        guard let turn = entries[sessionID ?? ""]?.turn,
              assistantID == nil || assistantID == turn.assistantID else { return nil }
        return turn
    }

    /// - Input: an attempt identity.
    /// - Output: whether this very attempt is current and active.
    /// - What: guards late asynchronous events and the corresponding UI writes.
    /// - Dependencies: `TurnPhase.isActive`.
    package func isActive(_ turn: Turn) -> Bool {
        guard let entry = entries[turn.sessionID ?? ""], entry.turn == turn else { return false }
        return entry.machine.phase.isActive
    }

    /// - Input: next phase and attempt.
    /// - Output: whether the active attempt accepted the transition.
    /// - What: terminal and superseded attempts cannot be reanimated by callbacks.
    /// - Dependencies: `TurnPhaseMachine.move(to:)`.
    @discardableResult
    package func move(to phase: TurnPhase, for turn: Turn) -> Bool {
        guard isActive(turn), var entry = entries[turn.sessionID ?? ""],
              entry.machine.move(to: phase) else { return false }
        storeAndNotifyTerminal(entry, for: turn.sessionID ?? "")
        return true
    }

    /// - Input: engine event, attempt and receipt time.
    /// - Output: whether the event still belongs to an active attempt.
    /// - What: changes the phase and authorizes reduction of that same event together.
    /// - Dependencies: `DirectTurnPhaseLogic`.
    @discardableResult
    package func receive(_ event: TurnEvent, for turn: Turn, now: Date = Date()) -> Bool {
        guard isActive(turn), var entry = entries[turn.sessionID ?? ""] else { return false }
        let previous = entry.machine.phase
        DirectTurnPhaseLogic.apply(&entry.machine, event: event, now: now)
        if entry.machine.phase != previous { storeAndNotifyTerminal(entry, for: turn.sessionID ?? "") }
        return true
    }

    /// - Input: chat id (nil is the work before a chat id is assigned).
    /// - Output: its phase, if known.
    /// - What: reads the same state for every presentation.
    /// - Dependencies: none.
    package func phase(for sessionID: String?) -> TurnPhase? {
        guard let entry = entries[sessionID ?? ""] else {
            // An absent scope has no per-chat observation yet. Observe first
            // appearances, not subsequent phases or stream bytes in other chats.
            _ = addedScopeRevision
            return nil
        }
        _ = entry.observation.revision
        return entry.machine.phase
    }

    /// - Input: none.
    /// - Output: whether any session has work.
    /// - What: global close/quit guard, independent of the currently selected chat.
    /// - Dependencies: `TurnPhase.isActive`.
    package var hasActiveTurn: Bool {
        _ = activityRevision
        return entries.values.contains { $0.machine.phase.isActive }
    }

    /// - Input: none.
    /// - Output: session ids with active turns (without the unassigned scope).
    /// - What: sidebar and composer read this projection, not copied flags.
    /// - Dependencies: `TurnPhase.isActive`.
    package var activeSessionIDs: Set<String> {
        _ = activityRevision
        return Set(entries.compactMap { id, entry in
            !id.isEmpty && entry.machine.phase.isActive ? id : nil
        })
    }

    /// - Input: chat id.
    /// - Output: none.
    /// - What: forgets a deleted chat and invalidates its queued callbacks.
    /// - Dependencies: none.
    package func remove(sessionID: String) {
        // Deletion discards its diagnostic observer; do not recreate a deleted chat's log.
        store(nil, for: sessionID)
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: discards old entries during a reset and invalidates all their identities.
    /// - Dependencies: none.
    package func reset() {
        let hadActivity = hasActiveTurn
        let observed = entries.values.map(\.observation)
        entries.removeAll()
        for observation in observed { observation.revision &+= 1 }
        if hadActivity { activityRevision &+= 1 }
    }

    /// - Input: newly accepted phase and scope.
    /// - Output: none.
    /// - What: consumes the passive observer once, after updating ownership.
    /// - Dependencies: store.
    private func storeAndNotifyTerminal(_ value: Entry, for scope: String) {
        var entry = value
        let terminal = value.machine.phase.isActive ? nil : value.onTerminal
        if terminal != nil { entry.onTerminal = nil }
        store(entry, for: scope)
        terminal?(entry.machine.phase)
    }

    /// - Input: replacement entry and its scope.
    /// - Output: none.
    /// - What: notifies only the changed phase scope; activity observers
    ///   update only when active membership changes.
    /// - Dependencies: `TurnPhase.isActive`.
    private func store(_ entry: Entry?, for scope: String) {
        let previous = entries[scope]
        let wasActive = previous?.machine.phase.isActive == true
        entries[scope] = entry
        if let previous {
            previous.observation.revision &+= 1
        } else if entry != nil {
            addedScopeRevision &+= 1
        }
        if wasActive != (entry?.machine.phase.isActive == true) { activityRevision &+= 1 }
    }

    /// - Input: chat id.
    /// - Output: the active phase label, if any.
    /// - What: exposes the label used by both the indicator and console.
    /// - Dependencies: `TurnPhase.label`.
    package func label(for sessionID: String?) -> String? {
        phase(for: sessionID)?.label
    }
}

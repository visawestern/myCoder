import Foundation
import Observation

import MyCoderCore

/// Owns each live local turn and its machine. A session is a display scope,
/// not a callback identity: an old transport cannot mutate a later attempt
/// even when both write to the same assistant row.
@MainActor
@Observable
package final class TurnPhaseCenter {
    /// A read-only view of sibling activity for history repair. Never used to stop a peer.
    @ObservationIgnored weak var workspaceActivity: WorkspaceChatActivity?

    package struct Turn: Equatable, Sendable {
        package let sessionID: String?
        package let assistantID: String?
        fileprivate let nonce: UUID
    }

    /// A retry affordance belongs to one attempt and one visit of its chat.
    package struct RetryPresentation: Sendable {
        fileprivate let turn: Turn
        fileprivate let visitID: UUID
        package let signal: RetryNowSignal
    }

    @Observable
    fileprivate final class PhaseObservation {
        var revision: UInt = 0
    }

    private struct Entry {
        let turn: Turn
        var machine: TurnPhaseMachine
        let observation: PhaseObservation
        let retrySignal: RetryNowSignal
        var onTerminal: (@MainActor (TurnPhase) -> Void)?
    }

    private struct PhaseInvalidation {
        var scopes: [ObjectIdentifier: PhaseObservation] = [:]
        var addedScope = false
        var activityChanged = false

        var isEmpty: Bool { scopes.isEmpty && !addedScope && !activityChanged }
    }

    @ObservationIgnored private var pendingInvalidation = PhaseInvalidation()
    @ObservationIgnored private var notifyingObservers = false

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
                    retrySignal: RetryNowSignal(),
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

    /// - Input: The originating transport's exact turn.
    /// - Output: Its private retry signal while it owns the attempt.
    /// - What: Separate all sessions and each new attempt, including same-row retries.
    /// - Dependencies: isActive, RetryNowSignal.
    package func retrySignal(for turn: Turn) -> RetryNowSignal? {
        guard isActive(turn) else { return nil }
        return entries[turn.sessionID ?? ""]?.retrySignal
    }

    /// - Input: Visible chat and its current feed visit.
    /// - Output: The exact active attempt's presentation, if any.
    /// - What: Observe only this chat's phase revision, never a foreign wait.
    /// - Dependencies: phase, RetryPresentation.
    package func retryPresentation(for sessionID: String?, visitID: UUID) -> RetryPresentation? {
        guard let sessionID, !sessionID.isEmpty, phase(for: sessionID)?.isActive == true,
              let entry = entries[sessionID],
              entry.turn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true else { return nil }
        return RetryPresentation(turn: entry.turn, visitID: visitID, signal: entry.retrySignal)
    }

    /// - Input: Rendered retry receipt, interval ticket and currently visible feed ownership.
    /// - Output: Whether this exact wait accepted the one-shot click.
    /// - What: Deny foreign chats, stale A/B/A visits, terminal and replaced attempts.
    /// - Dependencies: retrySignal, request(inWait:).
    @discardableResult
    package func requestRetry(_ presentation: RetryPresentation, waitID: UUID,
                              visibleSessionID: String?, visibleVisitID: UUID) -> Bool {
        guard let visibleSessionID, presentation.visitID == visibleVisitID,
              presentation.turn.sessionID?.utf8.elementsEqual(visibleSessionID.utf8) == true,
              retrySignal(for: presentation.turn) === presentation.signal else { return false }
        return presentation.signal.request(inWait: waitID)
    }

    /// - Input: next phase and attempt.
    /// - Output: whether the attempt still owns delivery of this transition.
    /// - What: terminal and superseded attempts cannot be reanimated by callbacks.
    /// - Dependencies: `TurnPhaseMachine.move(to:)`.
    @discardableResult
    package func move(to phase: TurnPhase, for turn: Turn) -> Bool {
        let scope = turn.sessionID ?? ""
        guard isActive(turn), var entry = entries[scope] else { return false }
        let previous = entry.machine.phase
        guard entry.machine.move(to: phase) else { return false }
        if entry.machine.phase != previous { storeAndNotifyTerminal(entry, for: scope) }
        return ownsReceipt(for: turn, resultingPhase: entry.machine.phase)
    }

    /// - Input: engine event, attempt and receipt time.
    /// - Output: whether the exact attempt still owns delivery of this event.
    /// - What: rechecks the nonce after synchronous observation, which may
    ///   stop, delete or replace a turn before its consumer writes anything.
    /// - Dependencies: `DirectTurnPhaseLogic`, `TurnPhase.isActive`.
    @discardableResult
    package func receive(_ event: TurnEvent, for turn: Turn, now: Date = Date()) -> Bool {
        let scope = turn.sessionID ?? ""
        guard isActive(turn), var entry = entries[scope] else { return false }
        let previous = entry.machine.phase
        DirectTurnPhaseLogic.apply(&entry.machine, event: event, now: now)
        if entry.machine.phase != previous { storeAndNotifyTerminal(entry, for: scope) }
        return ownsReceipt(for: turn, resultingPhase: entry.machine.phase)
    }

    /// - Input: the originating turn and the result captured before observation.
    /// - Output: true only while the same nonce may deliver the result.
    /// - What: a normal terminal phase is allowed to retire its own turn,
    ///   but an observer cannot transfer the old receipt to a successor.
    /// - Dependencies: `TurnPhase.isActive`.
    private func ownsReceipt(for turn: Turn, resultingPhase: TurnPhase) -> Bool {
        guard let current = entries[turn.sessionID ?? ""], current.turn == turn else { return false }
        return resultingPhase.isActive ? current.machine.phase.isActive : current.machine.phase == resultingPhase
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
        notify(resetScopes: observed, addedScope: false, activityChanged: hadActivity)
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
        notify(scope: previous?.observation,
               addedScope: previous == nil && entry != nil,
               activityChanged: wasActive != (entry?.machine.phase.isActive == true))
    }

    /// - Input: changed per-scope observations and shared projection flags.
    /// - Output: none.
    /// - What: commits changes before notifying, and queues the invalidations
    ///   of synchronous observer actions until the current delivery returns.
    ///   Rewriting an observed revision from its own will-change callback
    ///   otherwise reenters the registrar instead of finishing that callback.
    /// - Dependencies: `PhaseInvalidation`.
    private func notify(scope: PhaseObservation? = nil, resetScopes: [PhaseObservation] = [],
                        addedScope: Bool, activityChanged: Bool) {
        guard scope != nil || !resetScopes.isEmpty || addedScope || activityChanged else { return }
        if notifyingObservers {
            if let scope { pendingInvalidation.scopes[ObjectIdentifier(scope)] = scope }
            for observation in resetScopes {
                pendingInvalidation.scopes[ObjectIdentifier(observation)] = observation
            }
            pendingInvalidation.addedScope = pendingInvalidation.addedScope || addedScope
            pendingInvalidation.activityChanged = pendingInvalidation.activityChanged || activityChanged
            return
        }
        notifyingObservers = true
        defer { notifyingObservers = false }
        // Normal stream events need no pending collection.
        if let scope { scope.revision &+= 1 }
        for observation in resetScopes { observation.revision &+= 1 }
        if addedScope { addedScopeRevision &+= 1 }
        if activityChanged { activityRevision &+= 1 }
        while !pendingInvalidation.isEmpty {
            let batch = pendingInvalidation
            pendingInvalidation = PhaseInvalidation()
            for observation in batch.scopes.values { observation.revision &+= 1 }
            if batch.addedScope { addedScopeRevision &+= 1 }
            if batch.activityChanged { activityRevision &+= 1 }
        }
    }

    /// - Input: chat id.
    /// - Output: the active phase label, if any.
    /// - What: exposes the label used by both the indicator and console.
    /// - Dependencies: `TurnPhase.label`.
    package func label(for sessionID: String?) -> String? {
        phase(for: sessionID)?.label
    }
}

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
        /// Storage provenance for this attempt; a UUID alone grants no live authority.
        package var ordinaryWireAttemptID: UUID { nonce }
    }

    /// A terminal model outcome has reached its durable-save boundary.
    /// Pending and committed reservations both exclude a conflicting Stop.
    package struct OrdinaryTerminalReservation: Equatable, Sendable {
        fileprivate let turn: Turn
        fileprivate let state: OrdinaryWireHistory.TurnState
        fileprivate let ticket: UUID
    }

    private struct OrdinaryTerminalClaim {
        let reservation: OrdinaryTerminalReservation
        var committed: Bool
        var presentationReady: Bool
    }

    @ObservationIgnored private var ordinaryTerminalClaims: [String: OrdinaryTerminalClaim] = [:]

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
        var legacyServeStopClient: MimoServeClient? = nil
    }

    /// An explicit Stop may abort only the retained transport of its exact
    /// previously admitted Serve attempt. No direct/ACP/unknown route can mint it.
    @MainActor package final class LegacyServeStopReceipt {
        fileprivate let center: ObjectIdentifier
        fileprivate let turn: Turn
        fileprivate let client: MimoServeClient
        fileprivate var started = false

        fileprivate init(center: ObjectIdentifier, turn: Turn, client: MimoServeClient) {
            self.center = center
            self.turn = turn
            self.client = client
        }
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
        ordinaryTerminalClaims.removeValue(forKey: scope)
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

    /// - Input: exact active legacy Serve attempt and retained physical client.
    /// - Output: true if this exact attempt owns that same transport.
    /// - What: only the host's admitted Serve path binds an abort target; no live selection or rebind.
    /// - Dependencies: current attempt nonce and MimoServeClient identity.
    @discardableResult package func bindLegacyServeStopClient(_ client: MimoServeClient, for turn: Turn) -> Bool {
        guard let id = turn.sessionID, !id.isEmpty, isActive(turn),
              let entry = entries[id], entry.turn.sessionID?.utf8.elementsEqual(id.utf8) == true else { return false }
        if let existing = entry.legacyServeStopClient { return existing === client }
        entries[id]?.legacyServeStopClient = client
        return true
    }

    /// - Input: the actual explicit Stop's active turn before local cancellation.
    /// - Output: at most one original Serve-only receipt; other routes need just local cancellation.
    /// - What: detach the client from the phase before notifying terminal observers.
    /// - Dependencies: exact active attempt and ordinary terminal reservation.
    package func takeLegacyServeStop(for turn: Turn) -> LegacyServeStopReceipt? {
        guard let id = turn.sessionID, isActive(turn), !isOrdinaryTerminalReserved(turn),
              let entry = entries[id], entry.turn.sessionID?.utf8.elementsEqual(id.utf8) == true,
              let client = entry.legacyServeStopClient else { return nil }
        entries[id]?.legacyServeStopClient = nil
        return .init(center: ObjectIdentifier(self), turn: turn, client: client)
    }

    /// - Input: one claimed original Serve Stop after the local cancellation committed.
    /// - Output: whether its one physical abort completed; false for stale/wrong receipts.
    /// - What: a successor may invalidate the scheduled abort, never redirect it to a new client.
    /// - Dependencies: exact cancelled phase, immutable client, physical dispatch authorization.
    package func dispatchLegacyServeStop(_ receipt: LegacyServeStopReceipt) async throws -> Bool {
        guard !receipt.started, ownsCancelledServeStop(receipt), let id = receipt.turn.sessionID else { return false }
        receipt.started = true
        try await receipt.client.abortSession(id: id, authorizeDispatch: {
            guard self.ownsCancelledServeStop(receipt) else { throw CancellationError() }
        })
        return true
    }

    /// - Input: exact claimed original Serve Stop receipt.
    /// - Output: true only while this same attempt owns its cancelled phase.
    /// - What: prevent a retired or foreign receipt from aborting a successor.
    /// - Dependencies: TurnPhaseCenter identity and exact stored turn ownership.
    private func ownsCancelledServeStop(_ receipt: LegacyServeStopReceipt) -> Bool {
        guard receipt.center == ObjectIdentifier(self), let id = receipt.turn.sessionID,
              let entry = entries[id], entry.turn == receipt.turn,
              entry.turn.sessionID?.utf8.elementsEqual(id.utf8) == true else { return false }
        return entry.machine.phase == .cancelled
    }

    /// - Input: actual terminal wire outcome of the exact currently active attempt.
    /// - Output: a new receipt-bound reservation, or nil if Stop/replacement won.
    /// - What: linearizes the terminal save before suspending to SQLite.
    /// - Dependencies: isActive and exact turn nonce.
    package func reserveOrdinaryTerminal(_ state: OrdinaryWireHistory.TurnState,
                                         for turn: Turn) -> OrdinaryTerminalReservation? {
        let scope = turn.sessionID ?? ""
        guard state != .inFlight, isActive(turn), ordinaryTerminalClaims[scope] == nil else { return nil }
        let reservation = OrdinaryTerminalReservation(turn: turn, state: state, ticket: UUID())
        ordinaryTerminalClaims[scope] = .init(reservation: reservation, committed: false, presentationReady: false)
        return reservation
    }

    /// - Input: Exact attempt-specific terminal ticket.
    /// - Output: True while the same turn owns its active reservation.
    /// - What: Reject retired and superseded tickets.
    /// - Dependencies: ordinaryTerminalClaims.
    package func ownsOrdinaryTerminalReservation(_ reservation: OrdinaryTerminalReservation) -> Bool {
        isActive(reservation.turn)
            && ordinaryTerminalClaims[reservation.turn.sessionID ?? ""]?.reservation == reservation
    }

    /// - Input: the same ticket after the storage transaction committed.
    /// - Output: true only while the exact active attempt still owns delivery.
    /// - What: leave Stop blocked until the matching terminal body is delivered.
    /// - Dependencies: exact reservation.
    package func acknowledgeOrdinaryTerminal(_ reservation: OrdinaryTerminalReservation) -> Bool {
        guard ownsOrdinaryTerminalReservation(reservation) else { return false }
        let scope = reservation.turn.sessionID ?? ""
        ordinaryTerminalClaims[scope]?.committed = true
        return true
    }

    /// - Input: same exact durable terminal state selecting the presentation writer.
    /// - Output: permits only one immediate terminal phase transition.
    /// - What: prevents a late generic phase callback from closing a reserved
    ///   turn before its exact assistant body has been attempted by MessageStore.
    /// - Dependencies: committed ordinary reservation and MainActor.
    package func admitOrdinaryTerminalPresentation(_ state: OrdinaryWireHistory.TurnState, for turn: Turn) -> Bool {
        guard committedOrdinaryTerminalState(for: turn) == state else { return false }
        let scope = turn.sessionID ?? ""
        guard ordinaryTerminalClaims[scope]?.presentationReady == false else { return false }
        ordinaryTerminalClaims[scope]?.presentationReady = true
        return true
    }

    /// Releases only an exact ticket. A stale failure never clears a
    /// replacement attempt's reservation.
    /// - Input: Exact attempted terminal-save ticket.
    /// - Output: None.
    /// - What: Release only the matching claim; successors are untouched.
    /// - Dependencies: ordinaryTerminalClaims.
    package func releaseOrdinaryTerminal(_ reservation: OrdinaryTerminalReservation) {
        let scope = reservation.turn.sessionID ?? ""
        guard ordinaryTerminalClaims[scope]?.reservation == reservation else { return }
        ordinaryTerminalClaims.removeValue(forKey: scope)
    }

    /// - Input: Exact captured phase turn.
    /// - Output: True while it owns a terminal reservation.
    /// - What: Prevent Stop or replacement from racing a terminal CAS.
    /// - Dependencies: TurnPhaseCenter active identity and claims.
    package func isOrdinaryTerminalReserved(_ turn: Turn) -> Bool {
        isActive(turn) && ordinaryTerminalClaims[turn.sessionID ?? ""]?.reservation.turn == turn
    }

    /// - Input: The exact active ordinary turn.
    /// - Output: Durably acknowledged terminal state, if any.
    /// - What: A reservation itself does not claim persistence.
    /// - Dependencies: ordinaryTerminalClaims.
    package func committedOrdinaryTerminalState(for turn: Turn) -> OrdinaryWireHistory.TurnState? {
        guard isOrdinaryTerminalReserved(turn), let claim = ordinaryTerminalClaims[turn.sessionID ?? ""],
              claim.committed else { return nil }
        return claim.reservation.state
    }

    /// End attempt-specific saving authority only during the bound sender's
    /// teardown. Any committed ledger not presented remains typed recovery data.
    /// - Input: Exact sender turn at teardown.
    /// - Output: None.
    /// - What: Release only its own pending or committed claim.
    /// - Dependencies: releaseOrdinaryTerminal.
    package func abandonOrdinaryTerminalReservation(for turn: Turn) {
        let scope = turn.sessionID ?? ""
        guard let claim = ordinaryTerminalClaims[scope], claim.reservation.turn == turn else { return }
        releaseOrdinaryTerminal(claim.reservation)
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
        if let claim = ordinaryTerminalClaims[scope], claim.reservation.turn == turn {
            guard claim.committed, claim.presentationReady, !phase.isActive else { return false }
            switch (claim.reservation.state, phase) {
            case (.completed, .finished), (.completed, .failed),
                 (.failed, .failed), (.interrupted, .failed), (.interrupted, .cancelled): break
            default: return false
            }
        }
        let previous = entry.machine.phase
        guard entry.machine.move(to: phase) else { return false }
        if !entry.machine.phase.isActive { ordinaryTerminalClaims.removeValue(forKey: scope) }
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
        // Passive console delivery is fine; no late transport event can
        // cancel, restart or finalize a reserved storage transaction.
        if isOrdinaryTerminalReserved(turn), entry.machine.phase != previous { return false }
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
        ordinaryTerminalClaims.removeValue(forKey: sessionID)
        store(nil, for: sessionID)
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: discards old entries during a reset and invalidates all their identities.
    /// - Dependencies: none.
    package func reset() {
        let hadActivity = hasActiveTurn
        let observed = entries.values.map(\.observation)
        ordinaryTerminalClaims.removeAll()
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
        if !entry.machine.phase.isActive { entry.legacyServeStopClient = nil }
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

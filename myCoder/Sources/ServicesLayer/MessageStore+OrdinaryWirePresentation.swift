import Foundation
import MyCoderCore
import MyCoderStorage

/// A display-write capability for one already captured ordinary attempt.
/// The persisted ledger CAS is still the independent storage authority.
@MainActor
package struct OrdinaryWirePresentationBinding {
    struct Key: Hashable {
        let session: Data
        let assistant: Data
        init(sessionID: String, assistantID: String) {
            session = Data(sessionID.utf8)
            assistant = Data(assistantID.utf8)
        }
    }

    package let turn: TurnPhaseCenter.Turn
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let assistantID: String
    package let bridge: DatabaseBridge
    let phases: TurnPhaseCenter

    package init?(turn: TurnPhaseCenter.Turn, owner: OrdinaryStoredHistoryOwner,
                  storage: LocalCommandStorageStamp, bridge: DatabaseBridge, phases: TurnPhaseCenter) {
        guard let assistantID = turn.assistantID, !assistantID.isEmpty,
              turn.sessionID?.utf8.elementsEqual(owner.sessionID.utf8) == true else { return nil }
        self.turn = turn
        self.owner = owner
        self.storage = storage
        self.assistantID = assistantID
        self.bridge = bridge
        self.phases = phases
    }

    var key: Key { .init(sessionID: owner.sessionID, assistantID: assistantID) }

    /// - Input: Another ordinary wire presentation binding.
    /// - Output: True for exact attempt, owner and storage identity.
    /// - What: Deny ambiguous or stale writer identity.
    /// - Dependencies: Byte-exact key, bridge and phase-center object identity.
    func same(_ rhs: Self) -> Bool {
        turn == rhs.turn && key == rhs.key && owner == rhs.owner && storage == rhs.storage
            && bridge === rhs.bridge && phases === rhs.phases
    }
}

struct OrdinaryPendingTerminalBody {
    let message: Message
    let revision: Int
}

extension MessageStore {
    /// - Input: Exact chat identifier (nil means no saved chat).
    /// - Output: True while any ordinary attempt for this chat still owns its writer.
    /// - What: Stop can retire the phase before a physically started tool returns;
    ///   never replace that phase until the exact capture has drained and unbound.
    /// - Dependencies: ordinaryWireBindings, byte-exact stored owner.
    package func hasUnsettledOrdinaryWirePresentation(sessionID: String?) -> Bool {
        guard let sessionID, !sessionID.isEmpty else { return false }
        let exact = Data(sessionID.utf8)
        return ordinaryWireBindings.keys.contains { $0.session == exact }
    }

    /// - Input: exact ordinary attempt, its immutable owner/stamp and phase center.
    /// - Output: true only for a currently active, not yet registered row.
    /// - What: retire the old timer before any new attempt-specific snapshot.
    /// - Dependencies: StreamingMessageWriter.cancel and live turn identity.
    package func bindOrdinaryWirePresentation(_ binding: OrdinaryWirePresentationBinding) -> Bool {
        guard let actual = dbBridge as? DatabaseBridge, actual === binding.bridge,
              binding.phases.isActive(binding.turn),
              !hasUnsettledOrdinaryWirePresentation(sessionID: binding.owner.sessionID) else { return false }
        streamingWriter.cancel(id: binding.assistantID, sessionID: binding.owner.sessionID)
        ordinaryWireBindings[binding.key] = binding
        ordinaryWireBodyRevisions[binding.key] = -1
        ordinaryWireTerminalReady.removeValue(forKey: binding.key)
        ordinaryWireTerminalBodySaved.remove(binding.key)
        ordinaryWirePendingTerminal.removeValue(forKey: binding.key)
        return true
    }

    /// - Input: the original presentation binding.
    /// - Output: none; stale release never removes a successor's timer or entry.
    /// - What: an existing ledger continues to fence generic storage writes.
    /// - Dependencies: exact binding comparison and StreamingMessageWriter.cancel.
    package func unbindOrdinaryWirePresentation(_ binding: OrdinaryWirePresentationBinding) {
        guard let live = ordinaryWireBindings[binding.key], live.same(binding) else { return }
        streamingWriter.cancel(id: binding.assistantID, sessionID: binding.owner.sessionID)
        let abandonedReservation = binding.phases.isOrdinaryTerminalReserved(binding.turn)
        binding.phases.abandonOrdinaryTerminalReservation(for: binding.turn)
        ordinaryWireBindings.removeValue(forKey: binding.key)
        ordinaryWireBodyRevisions.removeValue(forKey: binding.key)
        ordinaryWireTerminalReady.removeValue(forKey: binding.key)
        ordinaryWireTerminalBodySaved.remove(binding.key)
        if ordinaryWirePendingTerminal.removeValue(forKey: binding.key) != nil || abandonedReservation {
            // A failed/ambiguous ledger end must not claim this visible Stop
            // as durable. The prior database shell remains for exact recovery.
            updateHistoryFailure(id: binding.assistantID, sessionID: binding.owner.sessionID, failed: true)
        }
    }

    /// - Input: a captured ordinary display binding.
    /// - Output: true only while the same storage and row admission remain installed.
    /// - What: the caller additionally verifies exact owner/schema and phase before provider dispatch.
    /// - Dependencies: ordinaryWireBindings.
    package func hasOrdinaryWirePresentation(_ binding: OrdinaryWirePresentationBinding) -> Bool {
        ordinaryWireBindings[binding.key]?.same(binding) == true
            && (dbBridge as? DatabaseBridge) === binding.bridge
    }

    /// - Input: Exact session and assistant row IDs.
    /// - Output: The installed writer binding, if any.
    /// - What: Lookup without fallback to another row.
    /// - Dependencies: ordinaryWireBindings.
    func ordinaryWireBinding(sessionID: String, assistantID: String) -> OrdinaryWirePresentationBinding? {
        ordinaryWireBindings[.init(sessionID: sessionID, assistantID: assistantID)]
    }

    /// - Input: Optional captured binding and exact output row IDs.
    /// - Output: True only for the same active binding or unchanged absence.
    /// - What: Do not let an old generic callback borrow a new ledger writer.
    /// - Dependencies: TurnPhaseCenter and byte-exact key.
    func ordinaryBindingIsCurrent(_ binding: OrdinaryWirePresentationBinding?, sessionID: String, assistantID: String) -> Bool {
        let live = ordinaryWireBinding(sessionID: sessionID, assistantID: assistantID)
        if let binding {
            return live?.same(binding) == true && binding.phases.isActive(binding.turn)
        }
        return live == nil
    }

    /// - Input: the binding present when the streaming snapshot was captured.
    /// - Output: a writer which cannot borrow another turn's identity at flush.
    /// - What: use only the dedicated conditional DB writer; never fall back to generic save on failure.
    /// - Dependencies: exact phase/binding check, saveOrdinaryWireMessage.
    func scopedOrdinaryWireWrite(_ binding: OrdinaryWirePresentationBinding) -> StreamingMessageWriter.ScopedWrite {
        let (revision, overflow) = (ordinaryWireBodyRevisions[binding.key] ?? Int.max).addingReportingOverflow(1)
        guard hasOrdinaryWirePresentation(binding), !overflow else {
            return { [weak self] _, _ in
                self?.updateHistoryFailure(id: binding.assistantID, sessionID: binding.owner.sessionID, failed: true)
            }
        }
        ordinaryWireBodyRevisions[binding.key] = revision
        return { [weak self] message, sessionID in
            guard let self, self.hasOrdinaryWirePresentation(binding), binding.phases.isActive(binding.turn),
                  sessionID.utf8.elementsEqual(binding.owner.sessionID.utf8),
                  message.id.utf8.elementsEqual(binding.assistantID.utf8), message.role == .assistant else { return }
            if message.isFinished, self.ordinaryWireTerminalReady[binding.key] == nil {
                // Stop retires the visible phase now, but the durable final row
                // must wait for this exact attempt's terminal ledger checkpoint.
                self.ordinaryWirePendingTerminal[binding.key] = .init(message: message, revision: revision)
                return
            }
            self.persistOrdinaryWireBody(message, revision: revision, binding: binding)
        }
    }

    /// - Input: exact binding whose terminal checkpoint was durably acknowledged.
    /// - Output: flush its pending Stop body if the same retired attempt still owns it.
    /// - What: never finish a database body before its ledger or transfer a queued body to a successor.
    /// - Dependencies: phase receipt and typed conditional save.
    package func ordinaryWireLedgerDidFinish(_ binding: OrdinaryWirePresentationBinding,
                                             state: OrdinaryWireHistory.TurnState) {
        guard state != .inFlight, hasOrdinaryWirePresentation(binding),
              binding.phases.turn(for: binding.turn.sessionID) == binding.turn else { return }
        ordinaryWireTerminalReady[binding.key] = state
        if let pending = ordinaryWirePendingTerminal.removeValue(forKey: binding.key) {
            // A user Stop snapshot is admissible only if Stop won before the
            // terminal reservation. Never convert a completed answer into Stop.
            guard state == .interrupted, pending.message.wasInterrupted else {
                updateHistoryFailure(id: binding.assistantID, sessionID: binding.owner.sessionID, failed: true)
                return
            }
            persistOrdinaryWireBody(pending.message, revision: pending.revision, binding: binding)
        }
    }

    /// - Input: The captured ordinary sender turn.
    /// - Output: Its installed committed terminal state, if any.
    /// - What: Validate current binding before responding.
    /// - Dependencies: ordinaryWireTerminalReady and exact presentation binding.
    func ordinaryTerminalLedgerState(for turn: TurnPhaseCenter.Turn) -> OrdinaryWireHistory.TurnState? {
        guard let session = turn.sessionID, let assistant = turn.assistantID,
              let binding = ordinaryWireBinding(sessionID: session, assistantID: assistant),
              binding.turn == turn, hasOrdinaryWirePresentation(binding) else { return nil }
        return ordinaryWireTerminalReady[binding.key]
    }

    /// - Input: The same writer binding, message and monotonic presentation revision.
    /// - Output: Typed DB write and exact terminal acknowledgement.
    /// - What: Generic persistence is never used after ordinary capture.
    /// - Dependencies: DatabaseBridge.saveOrdinaryWireMessage.
    private func persistOrdinaryWireBody(_ message: Message, revision: Int,
                                         binding: OrdinaryWirePresentationBinding) {
        guard hasOrdinaryWirePresentation(binding), binding.phases.turn(for: binding.turn.sessionID) == binding.turn else { return }
        let saved = binding.bridge.saveOrdinaryWireMessage(message, owner: binding.owner,
            attemptID: binding.turn.ordinaryWireAttemptID, expectedStorage: binding.storage, bodyRevision: revision)
        if message.isFinished {
            if saved { ordinaryWireTerminalBodySaved.insert(binding.key) }
            else { ordinaryWireTerminalBodySaved.remove(binding.key) }
        }
        updateHistoryFailure(id: message.id, sessionID: binding.owner.sessionID, failed: !saved)
    }

    /// - Input: currently finalizing exact turn.
    /// - Output: true only when the bound row's immediate terminal save did not fail.
    /// - What: a Stop still retires the turn; failed display persistence is not a completion receipt.
    /// - Dependencies: unacknowledgedHistoryIDs, ordinaryWireBinding.
    package func ordinaryTerminalPresentationSaved(_ turn: TurnPhaseCenter.Turn) -> Bool {
        guard let session = turn.sessionID, let assistant = turn.assistantID,
              let binding = ordinaryWireBinding(sessionID: session, assistantID: assistant) else { return true }
        return binding.turn == turn && hasOrdinaryWirePresentation(binding)
            && ordinaryWireTerminalReady[binding.key] != nil
            && ordinaryWireTerminalBodySaved.contains(binding.key)
            && ordinaryWirePendingTerminal[binding.key] == nil
            && !unacknowledgedHistoryIDs(sessionID: session).contains(where: { $0.utf8.elementsEqual(assistant.utf8) })
    }
}

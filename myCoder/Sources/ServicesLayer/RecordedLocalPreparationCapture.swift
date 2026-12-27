import Foundation
import MyCoderCore

/// A temporary, passive observation of existing local preparation admission.
/// It retains in-memory turn equality only; no operational nonce is exposed,
/// serialized or used to admit a request.
@MainActor
package final class RecordedLocalPreparationCapture {
    private let sessionID: Data
    private let assistantID: Data
    private let previous: TurnPhaseCenter.Turn?
    private let ordinal: Int
    private let kind: RecordedLocalPreparationAttempt.Kind
    private var consumed = false

    private init(sessionID: Data, assistantID: Data, previous: TurnPhaseCenter.Turn?,
                 ordinal: Int, kind: RecordedLocalPreparationAttempt.Kind) {
        self.sessionID = sessionID
        self.assistantID = assistantID
        self.previous = previous
        self.ordinal = ordinal
        self.kind = kind
    }

    /// - Input: existing captured local send and exact live busy retry, if any.
    /// - Output: optional metadata observation seed, never permission to retry.
    /// - What: check the actual pre-replacement phase/count and exact persisted owner.
    /// - Dependencies: existing retry plan and TurnPhaseCenter.
    package static func capture(retryCount: Int, retryPlan: SessionBusyRetryLogic.RetryPlan?,
                                retryTurn: TurnPhaseCenter.Turn?, phases: TurnPhaseCenter,
                                sessionID: String?, assistantID: String, messageID: String) -> Self? {
        guard let sessionID, !sessionID.isEmpty, !assistantID.isEmpty, !messageID.isEmpty else { return nil }
        if let retryPlan {
            guard (1...SessionBusyRetryLogic.maxRetries).contains(retryCount), retryCount == retryPlan.retryCount,
                  retryPlan.sessionID.utf8.elementsEqual(sessionID.utf8),
                  retryPlan.assistantMessageID.utf8.elementsEqual(assistantID.utf8),
                  retryPlan.messageID.utf8.elementsEqual(messageID.utf8),
                  let retryTurn, identifies(retryTurn, sessionID: sessionID, assistantID: assistantID),
                  phases.isActive(retryTurn),
                  case .retrying(let attempt, _) = phases.phase(for: sessionID),
                  attempt == retryCount + 1 else { return nil }
            return .init(sessionID: Data(sessionID.utf8), assistantID: Data(assistantID.utf8),
                         previous: retryTurn, ordinal: retryCount + 1, kind: .busyRetry)
        }
        guard retryCount == 0, retryTurn == nil else { return nil }
        return .init(sessionID: Data(sessionID.utf8), assistantID: Data(assistantID.utf8),
                     previous: phases.turn(for: sessionID), ordinal: 1, kind: .initial)
    }

    /// - Input: new actual local attempt returned by existing beginGeneration.
    /// - Output: immutable metadata receipt for that exact still-owned row.
    /// - What: neither the old busy phase nor later callback can become this observation.
    /// - Dependencies: current TurnPhaseCenter state and exact owner bytes.
    package func observe(turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
                         observedAt: Date = Date()) -> RecordedLocalPreparationReceipt? {
        guard !consumed, turn != previous,
              turn.sessionID.map({ Data($0.utf8) }) == sessionID,
              turn.assistantID.map({ Data($0.utf8) }) == assistantID,
              phases.isActive(turn), let session = turn.sessionID,
              phases.phase(for: session) == .preparing || phases.phase(for: session) == .requesting,
              let fact = RecordedLocalPreparationAttempt(ordinal: ordinal, kind: kind, observedAt: observedAt) else { return nil }
        consumed = true
        return .init(turn: turn, observation: fact)
    }

    /// - Input: existing live turn and captured chat/assistant IDs.
    /// - Output: exact byte identity, not a canonically equivalent alias.
    /// - What: diagnostic ownership only; no state or permission change.
    /// - Dependencies: UTF-8 byte equality.
    private static func identifies(_ turn: TurnPhaseCenter.Turn, sessionID: String, assistantID: String) -> Bool {
        turn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true
            && turn.assistantID?.utf8.elementsEqual(assistantID.utf8) == true
    }
}

/// Only the actual assistant row creation/update can consume this value.
/// No raw owner/nonce is put into the Codable observation.
@MainActor
package struct RecordedLocalPreparationReceipt {
    fileprivate let turn: TurnPhaseCenter.Turn
    fileprivate let observation: RecordedLocalPreparationAttempt

    /// - Input: existing exact row-producing turn and its current phase owner.
    /// - Output: observed metadata or nil when ownership has already been lost.
    /// - What: old or foreign attempts never gain new authority from this receipt.
    /// - Dependencies: TurnPhaseCenter's private equality.
    package func value(for current: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) -> RecordedLocalPreparationAttempt? {
        turn == current && phases.isActive(current) ? observation : nil
    }
}

/// Optional passive recording argument of an existing row writer. The
/// originating active mechanism remains responsible for all row mutations.
@MainActor
package struct RecordedLocalPreparationRowWrite {
    private let receipt: RecordedLocalPreparationReceipt
    private let phases: TurnPhaseCenter

    package init(receipt: RecordedLocalPreparationReceipt, phases: TurnPhaseCenter) {
        self.receipt = receipt
        self.phases = phases
    }

    /// - Input: actual row and captured/actual feed key bytes, after publication callbacks.
    /// - Output: same row with a valid observation, or unchanged.
    /// - What: never changes active admission, row identity or the original mutation.
    /// - Dependencies: exact assistant/chat bytes and current private turn identity.
    func record(into row: inout Message, sessionID: String, actualFeedKey: String?, allowingNewFeed: Bool) {
        guard !sessionID.isEmpty, row.role == .assistant,
              receipt.turn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              receipt.turn.assistantID?.utf8.elementsEqual(row.id.utf8) == true,
              actualFeedKey.map({ $0.utf8.elementsEqual(sessionID.utf8) }) ?? allowingNewFeed,
              let fact = receipt.value(for: receipt.turn, phases: phases) else { return }
        row.recordedLocalPreparationAttempts = row.recordedLocalPreparationAttempts?.appending(fact)
            ?? RecordedLocalPreparationAttempts([fact])
    }
}

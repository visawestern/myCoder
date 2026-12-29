import Foundation
import MyCoderCore

/// Bridge from the actual H05 verified SQLite snapshot and a separately
/// observed physical read. No network/filesystem reads, no execution,
// and no permission or automatic result replay.
package enum OrdinaryRepeatReadLedgerAdapter<VisitStamp: Equatable & Sendable> {
    package typealias Policy = OrdinaryRepeatReadPolicy<LocalCommandStorageStamp, VisitStamp>

    /// An in-memory anchor after an H05 result checkpoint. The stored row
    /// incarnation is intentionally not exposed to other modules. This must
    /// not be reconstructed from old wire text or persisted generic cards.
    package struct Anchor: Sendable {
        fileprivate let request: Policy.Request
        fileprivate let incarnation: UUID
        fileprivate let checkpointRevision: Int
        fileprivate let eventOrdinal: Int
        fileprivate let callID: String
        fileprivate let key: Policy.ReadKey
        fileprivate let outputDigest: Data
    }

    /// - Input: actual H04/H05 authored proof and captured exact live scope.
    /// - Output: request with the real authored body/attachment hash.
    /// - What: no invented UUID or model-derived human intent.
    /// - Dependencies: OrdinaryWireAuthoredProof, scope exact byte equality.
    package static func capturedRequest(proof: OrdinaryWireAuthoredProof, owner: OrdinaryWireHistory.Owner,
                                        scope: Policy.Scope) -> Policy.Request? {
        guard proof.storage == scope.storage, proof.owner == storedOwner(scope),
              equals(owner.sessionID, proof.owner.sessionID),
              equals(owner.userID, proof.userID), equals(owner.assistantID, proof.assistantID),
              proof.authoredHash.count == 32 else { return nil }
        return .init(scope: scope, owner: owner, authoredRevision: proof.authoredHash)
    }

    /// - Input: fresh H05 snapshot *after* the actual host observed read and
    ///   appended/checkpointed its exact tool result. The original typed call
    ///   is found in that ledger, not guessed from the returned text.
    /// - Output: incarnation-bound physical read anchor or nil.
    /// - What: match actual successful local dispatch to one exact native
    ///   result without interpreting the content as a success signal.
    /// - Dependencies: capture's ordinal/callID, physical observation, H05.
    package static func anchor(afterCheckpoint snapshot: OrdinaryStoredHistorySnapshot,
                               request: Policy.Request, eventOrdinal: Int, callID: String,
                               observation: OrdinaryPhysicalLocalReadObservation) -> Anchor? {
        guard let row = verifiedRow(snapshot, request: request),
              row.turn.state == .inFlight || row.turn.state == .completed,
              row.turn.events.indices.contains(eventOrdinal),
              row.turn.events[eventOrdinal].ordinal == eventOrdinal,
              case .native(let batch) = row.turn.events[eventOrdinal].event else { return nil }
        let calls = batch.calls.filter { equals($0.id, callID) }
        let results = batch.results.filter { equals($0.callID, callID) }
        guard calls.count == 1, results.count == 1, let key = Policy.readKey(for: calls[0].nativeCall),
              let executedKey = Policy.readKey(for: .init(name: observation.tool.rawValue,
                    arguments: NativeToolCall.jsonArguments(observation.normalizedArguments))),
              key == executedKey, results[0].kind == .observed, let text = results[0].wireText,
              let actual = OrdinaryPhysicalReadReceipt.verified(observation: observation,
                  call: calls[0].nativeCall, returnedText: text),
              results[0].physicalRead == actual else { return nil }
        return .init(request: request, incarnation: row.incarnation, checkpointRevision: row.revision,
                     eventOrdinal: eventOrdinal, callID: callID, key: key,
                     outputDigest: observation.returnedTextSHA256)
    }

    /// - Input: newly read exact H05 snapshot, live/captured request,
    ///   optional previously acquired physical anchor and actual human refresh.
    /// - Output: historical verified read classification (or denial / normal
    ///   explicit refresh). Never current filesystem replay from H05 alone.
    /// - What: validate the identical prior incarnation and completed body
    ///   before asking the pure policy; stale visit or reset cannot qualify.
    /// - Dependencies: verifiedRow, OrdinaryRepeatReadPolicy.
    package static func classify(afterFreshSnapshot snapshot: OrdinaryStoredHistorySnapshot,
                                 captured: Policy.Request, live: Policy.Request, call: NativeToolCall,
                                 anchor: Anchor?, fresh: Policy.FreshRequest? = nil) -> Policy.Decision {
        guard let anchor, let row = verifiedRow(snapshot, request: anchor.request),
              row.incarnation == anchor.incarnation, row.revision >= anchor.checkpointRevision,
              row.turn.state == .completed, row.bodyRevision >= 0,
              let assistant = snapshot.entries.first(where: {
                  $0.rowID == row.assistantRowID && equals($0.record.id, row.turn.owner.assistantID)
              }), assistant.record.isFinished else {
            return Policy.classify(captured: captured, live: live, call: call, fresh: fresh)
        }
        let ledger = Policy.Ledger(request: anchor.request, incarnation: row.incarnation,
            revision: row.revision, isCurrent: true, turn: row.turn)
        let receipt = Policy.PhysicalReadReceipt(request: anchor.request, incarnation: row.incarnation,
            ledgerRevision: row.revision, eventOrdinal: anchor.eventOrdinal, callID: anchor.callID,
            key: anchor.key, outcome: .successfulPhysicalLocalRead, wireResultSHA256: anchor.outputDigest,
            resourceVersion: nil)
        // A DB/CAS revision is not a current local resource revision. No
        // production source proves an unchanged filesystem resource yet.
        return Policy.classify(captured: captured, live: live, call: call,
                               ledger: ledger, receipt: receipt, fresh: fresh)
    }

    /// - Input: Coherent persisted H05 snapshot and captured human request.
    /// - Output: Exact current ledger row or nil.
    /// - What: Bind stored owner, generation, authored digest, row IDs and roles before considering historical read evidence.
    /// - Dependencies: OrdinaryStoredHistorySnapshot, OrdinaryWireLedgerCodec.
    private static func verifiedRow(_ snapshot: OrdinaryStoredHistorySnapshot,
                                    request: Policy.Request) -> OrdinaryRecordedWireLedger? {
        guard snapshot.includesOrdinaryWireLedger, snapshot.storage == request.scope.storage,
              snapshot.owner == storedOwner(request.scope),
              !snapshot.rejectedRecordedTurns.contains(where: {
                  $0.attemptID == request.owner.attemptID &&
                  equals($0.assistantID, request.owner.assistantID)
              }) else { return nil }
        let rows = snapshot.recordedTurns.filter { OrdinaryWireLedgerCodec.ownerMatches($0.turn.owner, request.owner) }
        guard rows.count == 1, let row = rows.first, row.isCurrent, row.storedOwner == snapshot.owner,
              row.authoredHash == request.authoredRevision, row.authoredHash.count == 32,
              row.revision >= 0,
              snapshot.entries.contains(where: { $0.rowID == row.userRowID
                  && equals($0.record.id, request.owner.userID) && $0.record.role == "user" }),
              snapshot.entries.contains(where: { $0.rowID == row.assistantRowID
                  && equals($0.record.id, request.owner.assistantID) && $0.record.role == "assistant" })
        else { return nil }
        return row
    }

    /// - Input: Captured repeat-read scope.
    /// - Output: Exact storage owner for chat, project and directory.
    /// - What: Map only the existing scope fields, without path alias or workspace inference.
    /// - Dependencies: OrdinaryStoredHistoryOwner.
    private static func storedOwner(_ scope: Policy.Scope) -> OrdinaryStoredHistoryOwner {
        .init(sessionID: scope.sessionID, storedProjectID: scope.projectID, storedDirectory: scope.directory)
    }

    /// - Input: Two string identities.
    /// - Output: True only for matching UTF-8 bytes.
    /// - What: Reject visually similar or canonically equivalent different stored IDs.
    /// - Dependencies: String.UTF8View.
    private static func equals(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
}

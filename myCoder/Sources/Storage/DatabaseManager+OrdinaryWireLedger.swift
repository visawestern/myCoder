import Foundation
import SQLite
import MyCoderCore

/// A live checkpoint CAS token; a decoded historical row never creates one.
package struct OrdinaryWireLedgerToken: Sendable {
    fileprivate let owner: OrdinaryWireHistory.Owner
    fileprivate let storage: LocalCommandStorageStamp
    fileprivate let incarnation: UUID
    fileprivate let revision: Int
}

/// Typed read evidence derived only from the same exact persisted SQL
/// snapshot as the corresponding raw message/parts. Not action permission.
package struct OrdinaryRejectedWireLedger: Sendable {
    package let assistantID: String
    package let attemptID: UUID
    /// The rejected row's decoded state is not replay authority. A current
    /// in-flight rejection still denotes unresolved prior execution.
    package let state: OrdinaryWireHistory.TurnState
    package let isCurrent: Bool
}

package struct OrdinaryRecordedWireLedger: Sendable {
    package let turn: OrdinaryWireHistory.Turn
    package let isCurrent: Bool
    package let revision: Int
    package let bodyRevision: Int
    package let userRowID: Int64
    package let assistantRowID: Int64
    package let retiredPresentation: OrdinaryRetiredWirePresentation?
    let storedOwner: OrdinaryStoredHistoryOwner
    let incarnation: UUID
    let writerEpoch: String
    let authoredHash: Data
}

struct OrdinaryWireOwnedPair {
    let owner: OrdinaryStoredHistoryOwner
    let userRowID: Int64
    let assistantRowID: Int64
    let authoredHash: Data
    let authoredBody: String
    let finished: Bool
    let body: String
    let reasoning: String?
    let assistantParts: [MessagePartRecord]
    let hadUsage: Bool
}

extension DatabaseManager {
    /// Exact capture closure contract. A nil previous revision may claim a
    /// new unfinished shell only, or consume an explicit fresh inactive
    /// same-row retry proof. All later checkpoints extend a CAS.
    /// - Input: Actual captured wire events, exact owner/storage, expected CAS revision and authored proof.
    /// - Output: Token for the committed exact attempt and revision.
    /// - What: Append/finish one current ledger or atomically retire an explicitly proved prior attempt.
    /// - Dependencies: requireWireStorage, wireOwnedPair, OrdinaryWireLedgerCodec.
    package func checkpointOrdinaryWireHistory(
        previousRevision: Int?, revision: Int, turn: OrdinaryWireHistory.Turn,
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
        authoredProof: OrdinaryWireAuthoredProof,
        retrying retryProof: OrdinaryWireRetryProof? = nil
    ) throws -> OrdinaryWireLedgerToken {
        try OrdinaryWireLedgerCodec.validate(turn)
        guard turn.owner.sessionID.utf8.elementsEqual(owner.sessionID.utf8) else {
            throw OrdinaryWireLedgerError.invalidOwner
        }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: OrdinaryWireLedgerToken?
            try connection.transaction(.immediate) {
                try requireWireStorage(expectedStorage, on: connection)
                let pair = try wireOwnedPair(connection, owner: owner,
                    userID: turn.owner.userID, assistantID: turn.owner.assistantID,
                    includeAssistantParts: previousRevision == nil)
                guard authoredProof.owner == owner, authoredProof.storage == expectedStorage,
                      authoredProof.userID.utf8.elementsEqual(turn.owner.userID.utf8),
                      authoredProof.assistantID.utf8.elementsEqual(turn.owner.assistantID.utf8),
                      authoredProof.userRowID == pair.userRowID,
                      authoredProof.assistantRowID == pair.assistantRowID,
                      authoredProof.authoredHash == pair.authoredHash,
                      let first = turn.events.first, case .user(let content) = first.event,
                      try OrdinaryWireLedgerCodec.preparedUserHash(content) == authoredProof.preparedUserHash
                else { throw OrdinaryWireLedgerError.invalidOwner }
                let old = try currentWireLedger(connection, assistantID: turn.owner.assistantID)
                let payload = Blob(bytes: Array(try OrdinaryWireLedgerCodec.encode(turn)))
                let epoch = expectedStorage.generation.ordinaryWriterEpoch
                let incarnation: UUID
                if let previousRevision {
                    guard retryProof == nil, let old, old.isCurrent,
                          old.writerEpoch == epoch, old.revision == previousRevision,
                          previousRevision >= 0, previousRevision < Int.max,
                          revision == previousRevision + 1,
                          OrdinaryWireLedgerCodec.ownerMatches(old.turn.owner, turn.owner),
                          matchesPair(old, pair: pair),
                          try OrdinaryWireLedgerCodec.extends(turn, previous: old.turn)
                    else { throw OrdinaryWireLedgerError.staleAttempt }
                    // An already finalized presentation row cannot be silently
                    // reopened by an ordinary progress checkpoint.
                    if pair.finished && turn.state == .inFlight { throw OrdinaryWireLedgerError.staleAttempt }
                    incarnation = old.incarnation
                    try connection.run("""
                        UPDATE ordinary_wire_ledger SET revision=?, state=?, payload=?
                        WHERE assistant_id=? COLLATE BINARY AND attempt_id=? COLLATE BINARY AND is_current=1
                          AND incarnation=? AND writer_epoch=? AND revision=?
                        """, Int64(revision), turn.state.rawValue, payload, turn.owner.assistantID,
                        turn.owner.attemptID.uuidString, incarnation.uuidString, epoch, Int64(previousRevision))
                    guard connection.changes == 1 else { throw OrdinaryWireLedgerError.staleAttempt }
                } else {
                    guard revision == 0, turn.state == .inFlight, turn.events.count == 1
                    else { throw OrdinaryWireLedgerError.invalidRevision }
                    try verifyOrdinaryWireClaimSuffix(connection, owner: owner, proof: authoredProof)
                    // The caller's earlier read is not the atomic admission.
                    // No initial claim (including a retry) may race a prior
                    // unresolved current attempt in this exact chat. Reuse
                    // the header-only guard inside this immediate transaction;
                    // never reenter the locked read wrapper here.
                    guard try connection.scalar(Self.unsettledOrdinaryWireHeaderSQL, owner.sessionID) == nil
                    else { throw OrdinaryWireLedgerError.staleAttempt }
                    if let old {
                        guard let retryProof, retryProof.matchesAuthored(authoredProof),
                              retryProof.priorAttemptID == old.turn.owner.attemptID,
                              retryProof.priorIncarnation == old.incarnation,
                              retryProof.priorRevision == old.revision,
                              retryProof.priorBodyRevision == old.bodyRevision,
                              sameRows(old.turn.owner, turn.owner), old.turn.owner.attemptID != turn.owner.attemptID,
                              old.turn.state != .inFlight, pair.finished, matchesPair(old, pair: pair)
                        else { throw OrdinaryWireLedgerError.staleAttempt }
                        let archived = try readRetiredWirePresentation(connection, pair: pair, assistantID: turn.owner.assistantID)
                        guard archived.validatesOwner(assistantID: turn.owner.assistantID),
                              try Self.presentationHash(archived) == retryProof.priorPresentationHash
                        else { throw OrdinaryWireLedgerError.staleAttempt }
                        let retiredPayload = try OrdinaryWireLedgerCodec.encode(
                            OrdinaryRetiredWirePayload(turn: old.turn, retiredPresentation: archived))
                        try connection.run("""
                            UPDATE ordinary_wire_ledger SET is_current=0,payload=?
                            WHERE assistant_id=? COLLATE BINARY AND attempt_id=? AND revision=? AND body_revision=?
                              AND incarnation=? AND is_current=1
                            """, Blob(bytes: Array(retiredPayload)), old.turn.owner.assistantID,
                            old.turn.owner.attemptID.uuidString, Int64(old.revision), Int64(old.bodyRevision), old.incarnation.uuidString)
                        guard connection.changes == 1 else { throw OrdinaryWireLedgerError.staleAttempt }
                    } else {
                        guard retryProof == nil, !pair.finished,
                              pair.body.utf8.elementsEqual(authoredProof.placeholderBody.utf8), pair.reasoning?.isEmpty != false,
                              pair.assistantParts.allSatisfy({ ["route_info","compiled_context","context_assembly"].contains($0.type) })
                        else { throw OrdinaryWireLedgerError.invalidPlaceholder }
                    }
                    incarnation = UUID()
                    try connection.run("""
                        INSERT INTO ordinary_wire_ledger(assistant_id,attempt_id,session_id,project_id,directory,
                          user_id,user_rowid,assistant_rowid,authored_hash,incarnation,writer_epoch,revision,is_current,state,payload)
                        VALUES(?,?,?,?,?,?,?,?,?,?,?,0,1,?,?)
                        """, turn.owner.assistantID, turn.owner.attemptID.uuidString, owner.sessionID, owner.storedProjectID,
                        owner.storedDirectory, turn.owner.userID, pair.userRowID, pair.assistantRowID,
                        Blob(bytes: Array(pair.authoredHash)), incarnation.uuidString, epoch, turn.state.rawValue, payload)
                    if old != nil {
                        try resetOrdinaryRetryPresentation(connection, pair: pair, owner: owner, attempt: turn.owner)
                    }
                }
                try requireWireStorage(expectedStorage, on: connection)
                result = .init(owner: turn.owner, storage: expectedStorage, incarnation: incarnation, revision: revision)
            }
            guard let result else { throw OrdinaryWireLedgerError.invalidLedger }
            return result
        }
    }

    /// Explicit recovery of an abandoned *previous prepared connection's*
    /// unfinished presentation. An in-flight wire becomes interrupted; an
    /// already terminal wire remains terminal even if its display commit was
    /// lost. Caller must separately verify no other live process or local
    /// turn owns the DB/attempt. Current epoch and finished rows cannot recover.
    /// - Input: Exact prior inactive attempt and confirmed absence of a live owner.
    /// - Output: Recovery token or explicit denial.
    /// - What: Mark unfinished previous-epoch presentation interrupted while preserving an already terminal actual wire outcome.
    /// - Dependencies: wireOwnedPair, withOrdinaryWirePermit, MessageMetadataCodec.
    package func recoverAbandonedOrdinaryWireHistory(
        owner: OrdinaryStoredHistoryOwner, assistantID: String, attemptID: UUID,
        expectedRevision: Int, expectedStorage: LocalCommandStorageStamp,
        confirmedNoLiveAttempt: Bool
    ) throws -> OrdinaryWireLedgerToken {
        guard confirmedNoLiveAttempt else { throw OrdinaryWireLedgerError.requiresConfirmedRecovery }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: OrdinaryWireLedgerToken?
            try connection.transaction(.immediate) {
                try requireWireStorage(expectedStorage, on: connection)
                guard let old = try currentWireLedger(connection, assistantID: assistantID),
                      old.turn.owner.attemptID == attemptID, old.revision == expectedRevision,
                      old.revision < Int.max,
                      old.writerEpoch != expectedStorage.generation.ordinaryWriterEpoch
                else { throw OrdinaryWireLedgerError.staleAttempt }
                let pair = try wireOwnedPair(connection, owner: owner,
                    userID: old.turn.owner.userID, assistantID: assistantID)
                guard matchesPair(old, pair: pair), !pair.finished else { throw OrdinaryWireLedgerError.staleAttempt }
                let turn = old.turn.state == .inFlight
                    ? OrdinaryWireHistory.Turn(owner: old.turn.owner, state: .interrupted, events: old.turn.events)
                    : old.turn
                try OrdinaryWireLedgerCodec.validate(turn)
                let next = expectedRevision + 1
                try connection.run("""
                    UPDATE ordinary_wire_ledger SET state=?,writer_epoch=?,revision=?,payload=?
                    WHERE assistant_id=? AND attempt_id=? AND incarnation=? AND revision=? AND writer_epoch=? AND is_current=1
                    """, turn.state.rawValue, expectedStorage.generation.ordinaryWriterEpoch, Int64(next),
                    Blob(bytes: Array(try OrdinaryWireLedgerCodec.encode(turn))), assistantID,
                    attemptID.uuidString, old.incarnation.uuidString, Int64(expectedRevision), old.writerEpoch)
                guard connection.changes == 1 else { throw OrdinaryWireLedgerError.staleAttempt }
                // Mark only the unfinished display as interrupted. Already
                // captured terminal wire status is not rewritten. Preserve raw
                // body, usage and parts; the generic repair stays fenced.
                try withOrdinaryWirePermit(connection, assistantID: assistantID, attemptID: attemptID) {
                    let stored = try connection.scalar("""
                        SELECT CAST(metadata AS BLOB) FROM messages WHERE rowid=? AND id=? COLLATE BINARY
                        """, pair.assistantRowID, assistantID)
                    let metadata: String?
                    if let stored {
                        guard let blob = stored as? Blob, let text = String(bytes: blob.bytes, encoding: .utf8),
                              text.utf8.elementsEqual(blob.bytes) else { throw OrdinaryWireLedgerError.invalidLedger }
                        metadata = text
                    } else { metadata = nil }
                    let marked = try MessageMetadataCodec.encodeInterruptedRecovery(metadata)
                    try connection.run("""
                        UPDATE messages SET is_finished=1,metadata=CAST(? AS TEXT)
                        WHERE rowid=? AND id=? COLLATE BINARY AND session_id=? COLLATE BINARY AND is_finished=0
                        """, Blob(bytes: Array(marked.utf8)), pair.assistantRowID, assistantID, owner.sessionID)
                    guard connection.changes == 1 else { throw OrdinaryWireLedgerError.staleAttempt }
                }
                try requireWireStorage(expectedStorage, on: connection)
                result = .init(owner: turn.owner, storage: expectedStorage, incarnation: old.incarnation, revision: next)
            }
            guard let result else { throw OrdinaryWireLedgerError.invalidLedger }
            return result
        }
    }

    /// - Input: Expected prepared generation/schema cookie and exact connection.
    /// - Output: Void on current storage or staleStorage.
    /// - What: Reject replacement or schema reset even with matching row IDs.
    /// - Dependencies: preparedReceipt, SQLite schema_version.
    func requireWireStorage(_ expected: LocalCommandStorageStamp, on connection: Connection) throws {
        guard preparedReceipt(for: connection) == expected.generation,
              try connection.scalar("PRAGMA schema_version") as? Int64 == expected.schemaVersion,
              preparedReceipt(for: connection) == expected.generation
        else { throw OrdinaryWireLedgerError.staleStorage }
    }

    /// - Input: Current transaction and exact assistant/attempt IDs, scoped mutation closure.
    /// - Output: Void after temporary permit and mutation succeed.
    /// - What: Install a row-specific permit only while this authenticated transaction writes, then remove it.
    /// - Dependencies: SQLite ordinary_wire_write_permit.
    func withOrdinaryWirePermit(_ connection: Connection, assistantID: String, attemptID: UUID,
                                body: () throws -> Void) throws {
        try connection.run("INSERT INTO ordinary_wire_write_permit(assistant_id,attempt_id) VALUES(?,?)",
                           assistantID, attemptID.uuidString)
        try body()
        try connection.run("DELETE FROM ordinary_wire_write_permit WHERE assistant_id=? AND attempt_id=?",
                           assistantID, attemptID.uuidString)
        guard connection.changes == 1 else { throw OrdinaryWireLedgerError.invalidLedger }
    }

    /// - Input: Two typed wire owners.
    /// - Output: Byte-exact same session/user/assistant row identity.
    /// - What: Compare owner row keys without merging canonical Unicode aliases.
    /// - Dependencies: UTF-8 byte equality.
    private func sameRows(_ old: OrdinaryWireHistory.Owner, _ new: OrdinaryWireHistory.Owner) -> Bool {
        old.sessionID.utf8.elementsEqual(new.sessionID.utf8) && old.userID.utf8.elementsEqual(new.userID.utf8)
            && old.assistantID.utf8.elementsEqual(new.assistantID.utf8)
    }

    /// - Input: Verified current ledger and raw owner-bound pair.
    /// - Output: True if stored owner, row incarnations and authored digest match.
    /// - What: Reject stale replay into a changed or moved source.
    /// - Dependencies: OrdinaryRecordedWireLedger, OrdinaryWireOwnedPair.
    func matchesPair(_ ledger: OrdinaryRecordedWireLedger, pair: OrdinaryWireOwnedPair) -> Bool {
        ledger.storedOwner == pair.owner && ledger.userRowID == pair.userRowID && ledger.assistantRowID == pair.assistantRowID
            && ledger.authoredHash == pair.authoredHash
    }
}

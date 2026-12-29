import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    struct CompactionCurrent {
        let ledger: OrdinaryRecordedWireLedger
        let snapshot: OrdinaryStoredHistorySnapshot
        let projection: OrdinaryWireHistory.ProjectedHistory
    }

    /// Within the caller's exact transaction. Derive the historical prefix
    /// from raw SQLite rows + H05, never from a caller-supplied group list.
    /// - Input: Existing exact transaction, current authored proof and physical turn owner.
    /// - Output: Actual durable current ledger and canonical prior projection.
    /// - What: Reconstruct the historical groups from complete raw SQL, authenticated wire evidence and current shell.
    /// - Dependencies: wireOwnedPair, readOrdinaryStoredHistoryInTransaction, projectWithLayout.
    func compactionCurrentSnapshot(
        _ connection: Connection, owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp,
        proof: OrdinaryWireAuthoredProof, physicalOwner: OrdinaryContextOverflowClassifier.Owner,
        dialect: OrdinaryWireHistory.Dialect, systemPrompt: String?
    ) throws -> CompactionCurrent {
        try requireWireStorage(storage, on: connection)
        guard proof.owner == owner, proof.storage == storage,
              physicalOwner.chatID == Data(owner.sessionID.utf8),
              let ledger = try currentWireLedger(connection, assistantID: proof.assistantID),
              ledger.turn.owner.attemptID == physicalOwner.turnID,
              ledger.turn.state == .inFlight,
              ledger.writerEpoch == storage.generation.ordinaryWriterEpoch,
              ledger.turn.owner.userID.utf8.elementsEqual(proof.userID.utf8),
              ledger.userRowID == proof.userRowID, ledger.assistantRowID == proof.assistantRowID,
              ledger.authoredHash == proof.authoredHash,
              let first = ledger.turn.events.first, case .user(let content) = first.event,
              try OrdinaryWireLedgerCodec.preparedUserHash(content) == proof.preparedUserHash
        else { throw OrdinaryCompactionJournalError.staleOwner }
        let pair = try wireOwnedPair(connection, owner: owner, userID: proof.userID, assistantID: proof.assistantID)
        guard matchesPair(ledger, pair: pair), !pair.finished else { throw OrdinaryCompactionJournalError.staleOwner }
        try verifyOrdinaryWireClaimSuffix(connection, owner: owner, proof: proof)
        let snapshot = try readOrdinaryStoredHistoryInTransaction(connection, owner: owner,
            expectedStorage: storage, includeOrdinaryWireLedger: true)
        guard let current = snapshot.entries.firstIndex(where: { $0.rowID == proof.userRowID }),
              snapshot.entries[current].record.id.utf8.elementsEqual(proof.userID.utf8),
              snapshot.entries.last?.rowID == proof.assistantRowID else { throw OrdinaryCompactionJournalError.staleOwner }
        let before = Array(snapshot.entries.prefix(current))
        let ids = Set(before.map { Data($0.record.id.utf8) })
        let prior = OrdinaryStoredHistorySnapshot(owner: owner, storage: storage, entries: before,
            recordedTurns: snapshot.recordedTurns.filter { ids.contains(Data($0.turn.owner.assistantID.utf8)) },
            rejectedRecordedTurns: snapshot.rejectedRecordedTurns.filter { ids.contains(Data($0.assistantID.utf8)) },
            includesOrdinaryWireLedger: true)
        let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: prior, owner: owner,
            expectedStorage: storage, currentUser: .init(sessionID: owner.sessionID, rowID: proof.userID, content: content),
            boundary: .beforeUserAppend)
        let projection = try OrdinaryWireHistory.projectWithLayout(prepared.prior, currentUser: prepared.currentUser,
            systemPrompt: systemPrompt, dialect: dialect)
        return .init(ledger: ledger, snapshot: snapshot, projection: projection)
    }
}

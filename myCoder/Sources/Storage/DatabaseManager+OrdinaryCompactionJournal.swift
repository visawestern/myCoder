import Foundation
import SQLite
import MyCoderCore

package enum OrdinaryCompactionJournalError: Error, Equatable, Sendable {
    case invalidSchema, staleOwner, invalidSource, duplicateReservation, staleReservation, invalidPhysicalReceipt
}

package struct OrdinaryCompactionReservation: Sendable {
    package let source: OrdinaryCompactionArchiveEvidence.Source
    let id: UUID
    let storedOwner: OrdinaryStoredHistoryOwner
    let storage: LocalCommandStorageStamp
    let assistantID: String
    let attemptID: UUID
    let incarnation: UUID
    let revision: Int
    let summaryCommand: UUID
    let summaryDigest: Data
    let summaryBytes: Int
}

package struct OrdinaryCompactionReappliedArchive: Sendable {
    package let replacement: OrdinaryCompactionArchiveEvidence.Replacement
    package let encodedBody: Data
}

extension DatabaseManager {
    private typealias Policy = OrdinaryEstimatedCompactionFallback
    private typealias Archive = OrdinaryCompactionArchiveEvidence
    private typealias Physical = OrdinaryCompactionPhysicalEvidence

    /// Durable one-attempt consumption before the first synthetic summary POST.
    /// No network or raw-history writes. A reservation is not dispatch authority.
    /// - Input: Exact captured owner/attempt, raw request, route and proposed summary command.
    /// - Output: Opaque consumed reservation or explicit refusal.
    /// - What: Persist one reservation before summary POST under canonical source and exact SQLite CAS.
    /// - Dependencies: compactionCurrentSnapshot, Archive.source, SQLite transaction.
    package func reserveOrdinaryCompaction(
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
        authoredProof: OrdinaryWireAuthoredProof, request: OrdinaryEstimatedCompactionFallback.Request,
        logicalRequest: UUID, endpoint: Data, dialect: OrdinaryWireHistory.Dialect, systemPrompt: String?,
        summaryCommand: UUID, summaryBody: Data
    ) throws -> OrdinaryCompactionReservation {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: OrdinaryCompactionReservation?
            try connection.transaction(.immediate) {
                let current = try compactionCurrentSnapshot(connection, owner: owner, storage: expectedStorage,
                    proof: authoredProof, physicalOwner: request.owner, dialect: dialect, systemPrompt: systemPrompt)
                guard Archive.matchesStoredProjection(current.projection, owner: request.owner,
                          body: request.encodedBody, layout: request.layout),
                      let source = Archive.source(request: request, owner: request.owner,
                          logicalRequest: logicalRequest, endpoint: endpoint, dialect: dialect),
                      summaryCommand != source.physicalRequest, summaryCommand != source.physicalAttempt,
                      Archive.matchesSummaryCommand(summaryBody, source: source)
                else { throw OrdinaryCompactionJournalError.invalidSource }
                let attempt = current.ledger.turn.owner
                guard try connection.scalar("""
                    SELECT id FROM ordinary_compaction_archive WHERE (assistant_id=? AND attempt_id=?)
                      OR (session_id=? AND logical_request=?) LIMIT 1
                    """, attempt.assistantID, attempt.attemptID.uuidString, owner.sessionID, logicalRequest.uuidString) == nil
                else { throw OrdinaryCompactionJournalError.duplicateReservation }
                let id = UUID(), digest = Physical.digest(summaryBody)
                try connection.run("""
                    INSERT INTO ordinary_compaction_archive(id,assistant_id,attempt_id,session_id,project_id,directory,
                      user_rowid,assistant_rowid,authored_hash,incarnation,writer_epoch,source_revision,
                      logical_request,source_payload,summary_command,summary_digest,summary_bytes,state)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,'reserved')
                    """, id.uuidString, attempt.assistantID, attempt.attemptID.uuidString, owner.sessionID,
                    owner.storedProjectID, owner.storedDirectory, current.ledger.userRowID, current.ledger.assistantRowID,
                    Blob(bytes: Array(current.ledger.authoredHash)), current.ledger.incarnation.uuidString,
                    current.ledger.writerEpoch, Int64(current.ledger.revision), logicalRequest.uuidString,
                    Blob(bytes: Array(try OrdinaryWireLedgerCodec.encode(source))), summaryCommand.uuidString,
                    Blob(bytes: Array(digest)), Int64(summaryBody.count))
                try requireWireStorage(expectedStorage, on: connection)
                result = .init(source: source, id: id, storedOwner: owner, storage: expectedStorage,
                    assistantID: attempt.assistantID, attemptID: attempt.attemptID, incarnation: current.ledger.incarnation,
                    revision: current.ledger.revision, summaryCommand: summaryCommand, summaryDigest: digest,
                    summaryBytes: summaryBody.count)
            }
            guard let result else { throw OrdinaryCompactionJournalError.invalidSource }
            return result
        }
    }

    /// Accepted only after host-confirmed physical summary and successor
    /// terminal response receipts, exact plan/bytes and a same-generation SQL CAS.
    /// - Input: Exact reservation, source/prepared bytes and typed actual physical receipt.
    /// - Output: Validated accepted replacement, or explicit failure.
    /// - What: Update only this reserved journal after exact source and physical proof; never overwrite raw history.
    /// - Dependencies: Archive.validate, compactionCurrentSnapshot, SQLite CAS.
    package func acceptOrdinaryCompaction(
        _ reservation: OrdinaryCompactionReservation, authoredProof: OrdinaryWireAuthoredProof,
        request: OrdinaryEstimatedCompactionFallback.Request, prepared: OrdinaryEstimatedCompactionFallback.Prepared,
        endpoint: Data, systemPrompt: String?, physical: OrdinaryCompactionPhysicalEvidence.Accepted
    ) throws -> OrdinaryCompactionArchiveEvidence.Replacement {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: Archive.Replacement?
            try connection.transaction(.immediate) {
                let current = try compactionCurrentSnapshot(connection, owner: reservation.storedOwner,
                    storage: reservation.storage, proof: authoredProof, physicalOwner: request.owner,
                    dialect: reservation.source.dialect, systemPrompt: systemPrompt)
                guard current.ledger.turn.owner.attemptID == reservation.attemptID,
                      current.ledger.incarnation == reservation.incarnation, current.ledger.revision == reservation.revision,
                      current.ledger.turn.owner.assistantID.utf8.elementsEqual(reservation.assistantID.utf8),
                      Archive.matchesStoredProjection(current.projection, owner: request.owner,
                          body: request.encodedBody, layout: request.layout),
                      let replacement = Archive.validate(prepared, source: reservation.source,
                          request: request, endpoint: endpoint)
                else { throw OrdinaryCompactionJournalError.staleReservation }
                guard physical.summary.kind == .summary, physical.successor.kind == .successor,
                      physical.summary.owner == request.owner, physical.summary.commandID == reservation.summaryCommand,
                      physical.summary.bodyDigest == reservation.summaryDigest, physical.summary.bodyBytes == reservation.summaryBytes,
                      physical.successor.owner == prepared.newOwner,
                      physical.successor.commandID == prepared.newOwner.requestID,
                      physical.successor.bodyDigest == replacement.successorDigest,
                      physical.successor.bodyBytes == replacement.successorBytes,
                      physical.summaryResponse.terminal.kind == .textStop,
                      physical.summaryResponse.terminal.finishReason == "stop",
                      physical.summaryResponse.terminal.normalizedTextDigest == physical.summaryTextDigest,
                      physical.summaryTextDigest == Physical.digest(Data(prepared.summaryText.utf8))
                else { throw OrdinaryCompactionJournalError.invalidPhysicalReceipt }
                let sourceData = try OrdinaryWireLedgerCodec.encode(reservation.source)
                let replacementData = try OrdinaryWireLedgerCodec.encode(replacement)
                let archivedResponse = OrdinaryCompactionArchivedResponse(physical: physical,
                    sourceData: sourceData, replacementData: replacementData)
                guard archivedResponse.matches(sourceData: sourceData, replacementData: replacementData,
                    replacement: replacement, command: reservation.summaryCommand,
                    summaryDigest: reservation.summaryDigest, summaryBytes: reservation.summaryBytes)
                else { throw OrdinaryCompactionJournalError.invalidPhysicalReceipt }
                let source = Blob(bytes: Array(sourceData))
                try connection.run("""
                    UPDATE ordinary_compaction_archive SET state='accepted',replacement_payload=?,accepted_response=?
                    WHERE id=? AND assistant_id=? AND attempt_id=? AND session_id=? AND project_id=? AND directory=?
                      AND incarnation=? AND writer_epoch=? AND source_revision=? AND state='reserved'
                      AND source_payload=? AND summary_command=? AND summary_digest=? AND summary_bytes=?
                      AND user_rowid=? AND assistant_rowid=? AND authored_hash=? AND logical_request=?
                    """, Blob(bytes: Array(replacementData)), Blob(bytes: Array(try OrdinaryWireLedgerCodec.encode(archivedResponse))),
                    reservation.id.uuidString, reservation.assistantID, reservation.attemptID.uuidString, reservation.storedOwner.sessionID,
                    reservation.storedOwner.storedProjectID, reservation.storedOwner.storedDirectory,
                    reservation.incarnation.uuidString, current.ledger.writerEpoch, Int64(reservation.revision),
                    source, reservation.summaryCommand.uuidString, Blob(bytes: Array(reservation.summaryDigest)),
                    Int64(reservation.summaryBytes), current.ledger.userRowID, current.ledger.assistantRowID,
                    Blob(bytes: Array(current.ledger.authoredHash)), reservation.source.logicalRequest.uuidString)
                guard connection.changes == 1 else { throw OrdinaryCompactionJournalError.staleReservation }
                try requireWireStorage(reservation.storage, on: connection)
                result = replacement
            }
            guard let result else { throw OrdinaryCompactionJournalError.staleReservation }
            return result
        }
    }

    /// Explicitly leave a failed/unknown attempt consumed. Reopening never
    /// reissues its reservation or reconstructs an execution permit.
    /// - Input: Exact live reservation to retire without success.
    /// - Output: Void on consumed abandoned state or stale error.
    /// - What: Preserve the consumed reservation even when the summary/retry failed.
    /// - Dependencies: requireWireStorage, SQLite CAS.
    package func abandonOrdinaryCompaction(_ reservation: OrdinaryCompactionReservation) throws {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try connection.transaction(.immediate) {
                try requireWireStorage(reservation.storage, on: connection)
                try connection.run("""
                    UPDATE ordinary_compaction_archive SET state='abandoned'
                    WHERE id=? AND assistant_id=? AND attempt_id=? AND session_id=? AND project_id=? AND directory=?
                      AND incarnation=? AND writer_epoch=? AND source_revision=? AND state='reserved'
                    """, reservation.id.uuidString, reservation.assistantID, reservation.attemptID.uuidString,
                    reservation.storedOwner.sessionID, reservation.storedOwner.storedProjectID,
                    reservation.storedOwner.storedDirectory, reservation.incarnation.uuidString,
                    reservation.storage.generation.ordinaryWriterEpoch, Int64(reservation.revision))
                guard connection.changes == 1 else { throw OrdinaryCompactionJournalError.staleReservation }
                try requireWireStorage(reservation.storage, on: connection)
            }
        }
    }

    /// Revalidate one latest accepted record against an already-authorized
    /// distinct new turn's complete raw projection. Route or source mismatch
    /// yields nil, not truncated raw history or a hidden network request.
    /// - Input: Current fresh authorized turn, exact raw body, route and complete group layout.
    /// - Output: One valid historical summary substitution or nil.
    /// - What: Revalidate the previous durable archive and exact current prefix without dispatching or deleting rows.
    /// - Dependencies: compactionCurrentSnapshot, Archive.reapply.
    package func reapplyOrdinaryCompactionArchive(
        owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp, authoredProof: OrdinaryWireAuthoredProof,
        physicalOwner: OrdinaryContextOverflowClassifier.Owner, endpoint: Data, dialect: OrdinaryWireHistory.Dialect,
        systemPrompt: String?, body: Data, layout: OrdinaryEstimatedCompactionFallback.Layout
    ) throws -> OrdinaryCompactionReappliedArchive? {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: OrdinaryCompactionReappliedArchive?
            try connection.transaction(.deferred) {
                let current = try compactionCurrentSnapshot(connection, owner: owner, storage: storage,
                    proof: authoredProof, physicalOwner: physicalOwner, dialect: dialect, systemPrompt: systemPrompt)
                guard Archive.matchesStoredProjection(current.projection, owner: physicalOwner, body: body, layout: layout)
                else { throw OrdinaryCompactionJournalError.invalidSource }
                let statement = try connection.prepare("""
                    SELECT CAST(attempt_id AS BLOB),CAST(assistant_id AS BLOB),user_rowid,assistant_rowid,authored_hash,
                           CAST(incarnation AS BLOB),
                           CASE WHEN length(source_payload)<=4194304 THEN source_payload END,
                           CASE WHEN length(replacement_payload)<=4194304 THEN replacement_payload END,source_revision,
                           CASE WHEN length(accepted_response)<=16384 THEN accepted_response END,
                           CAST(summary_command AS BLOB),summary_digest,summary_bytes
                    FROM ordinary_compaction_archive
                    WHERE session_id=? COLLATE BINARY AND project_id=? COLLATE BINARY AND directory=? COLLATE BINARY
                      AND state='accepted' AND attempt_id<>?
                    ORDER BY user_rowid DESC,rowid DESC LIMIT 1
                    """, owner.sessionID, owner.storedProjectID, owner.storedDirectory, physicalOwner.turnID.uuidString)
                guard let row = try statement.failableNext() else { return }
                guard row.count == 13, let attemptBytes = row[0] as? Blob, let assistant = row[1] as? Blob,
                      let attempt = UUID(uuidString: String(decoding: attemptBytes.bytes, as: UTF8.self)),
                      let urow = row[2] as? Int64, let arow = row[3] as? Int64,
                      let hash = row[4] as? Blob, let incarnation = row[5] as? Blob,
                      let sourceBytes = row[6] as? Blob, let replacementBytes = row[7] as? Blob,
                      let revision = row[8] as? Int64, let responseBytes = row[9] as? Blob,
                      let commandBytes = row[10] as? Blob,
                      let command = UUID(uuidString: String(decoding: commandBytes.bytes, as: UTF8.self)),
                      Data(command.uuidString.utf8) == Data(commandBytes.bytes),
                      let summaryDigest = row[11] as? Blob, let summaryBytes = row[12] as? Int64,
                      let byteCount = Int(exactly: summaryBytes)
                else { throw OrdinaryCompactionJournalError.invalidSource }
                guard let prior = current.snapshot.recordedTurns.first(where: {
                    $0.turn.owner.attemptID == attempt && Data($0.turn.owner.assistantID.utf8) == Data(assistant.bytes)
                }), prior.userRowID == urow, prior.assistantRowID == arow,
                      prior.authoredHash == Data(hash.bytes), Data(prior.incarnation.uuidString.utf8) == Data(incarnation.bytes),
                      prior.revision >= revision, prior.turn.state != .inFlight
                else { return }
                let decoder = JSONDecoder()
                let source = try decoder.decode(Archive.Source.self, from: Data(sourceBytes.bytes))
                let replacement = try decoder.decode(Archive.Replacement.self, from: Data(replacementBytes.bytes))
                let response = try decoder.decode(OrdinaryCompactionArchivedResponse.self, from: Data(responseBytes.bytes))
                guard try OrdinaryWireLedgerCodec.encode(source) == Data(sourceBytes.bytes),
                      try OrdinaryWireLedgerCodec.encode(replacement) == Data(replacementBytes.bytes),
                      try OrdinaryWireLedgerCodec.encode(response) == Data(responseBytes.bytes),
                      response.matches(sourceData: Data(sourceBytes.bytes), replacementData: Data(replacementBytes.bytes),
                          replacement: replacement, command: command, summaryDigest: Data(summaryDigest.bytes), summaryBytes: byteCount),
                      source == replacement.source, source.turn == attempt, source.chat == physicalOwner.chatID,
                      let newBody = Archive.reapply(replacement, owner: physicalOwner, endpoint: endpoint,
                          dialect: dialect, body: body, layout: layout) else { return }
                try requireWireStorage(storage, on: connection)
                result = .init(replacement: replacement, encodedBody: newBody)
            }
            return result
        }
    }
}

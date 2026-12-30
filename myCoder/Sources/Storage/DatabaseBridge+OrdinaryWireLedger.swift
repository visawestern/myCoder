import Foundation
import SQLite
import MyCoderCore

extension DatabaseBridge {
    /// - Input: Captured stored owner and expected storage stamp.
    /// - Output: Whether the same exact database owner still exists.
    /// - What: Bounded current-owner check immediately before physical dispatch.
    /// - Dependencies: DatabaseManager.readOrdinaryHistoryScope.
    package func isOrdinaryWireOwnerCurrent(owner: OrdinaryStoredHistoryOwner,
                                            expectedStorage: LocalCommandStorageStamp) -> Bool {
        guard let scope = try? db.readOrdinaryHistoryScope(sessionID: owner.sessionID, // best-effort: missing or failed owner probe denies physical dispatch
            expectedDirectory: owner.storedDirectory, expectedGeneration: expectedStorage.generation)
        else { return false }
        return scope.owner == owner && scope.storage == expectedStorage
    }

    /// An admitted engine callback can persist observed outcomes/termination
    /// after Stop. Do not cancel a noninitial receipt after the host observed
    /// the action; exact storage+attempt CAS remains mandatory.
    /// - Input: Exact captured attempt, expected revision/source proof and owner.
    /// - Output: Committed checkpoint completion or an explicit SQL failure.
    /// - What: Persist exact wire evidence on the storage queue; subsequent observed outcomes survive cancellation.
    /// - Dependencies: DatabaseManager.checkpointOrdinaryWireHistory, checked continuation.
    package func checkpointOrdinaryWireHistory(
        previousRevision: Int?, revision: Int, turn: OrdinaryWireHistory.Turn,
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
        authoredProof: OrdinaryWireAuthoredProof,
        retrying retryProof: OrdinaryWireRetryProof? = nil
    ) async throws {
        if previousRevision == nil { try Task.checkCancellation() }
        let manager = db
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.queue.async {
                do {
                    _ = try manager.checkpointOrdinaryWireHistory(previousRevision: previousRevision,
                        revision: revision, turn: turn, owner: owner, expectedStorage: expectedStorage,
                        authoredProof: authoredProof, retrying: retryProof)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// - Input: Explicit inactive prior attempt, exact original source and newly prepared current wire.
    /// - Output: Fresh opaque retry proof or explicit stale/ownership failure.
    /// - What: Read exact current source/presentation off the UI thread without granting action permission.
    /// - Dependencies: DatabaseManager.prepareOrdinaryWireRetryProof, checked continuation.
    package func prepareOrdinaryWireRetryProof(
        owner: OrdinaryStoredHistoryOwner, assistantID: String, priorAttemptID: UUID,
        expectedRevision: Int, expectedBodyRevision: Int, expectedStorage: LocalCommandStorageStamp,
        currentUser: OrdinaryWireHistory.CurrentUser, rawAuthoredText: String,
        knownNotices: [OrdinaryStoredHistoryProjection.ExpectedNotice], confirmedNoLiveAttempt: Bool
    ) async throws -> OrdinaryWireRetryProof {
        try Task.checkCancellation()
        let manager = db
        return try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    continuation.resume(returning: try manager.prepareOrdinaryWireRetryProof(
                        owner: owner, assistantID: assistantID, priorAttemptID: priorAttemptID,
                        expectedRevision: expectedRevision, expectedBodyRevision: expectedBodyRevision,
                        expectedStorage: expectedStorage, currentUser: currentUser, rawAuthoredText: rawAuthoredText,
                        knownNotices: knownNotices, confirmedNoLiveAttempt: confirmedNoLiveAttempt))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Explicit prior-epoch unfinished presentation repair. The caller
    /// must independently establish no live attempt/process still owns it.
    /// This is never called as a fallback inside an ordinary send.
    /// - Input: Confirmed inactive previous-epoch attempt, exact owner/revision/current storage.
    /// - Output: Committed recovery receipt or thrown stale failure.
    /// - What: Repair only a genuinely abandoned unfinished presentation on storage queue.
    /// - Dependencies: DatabaseManager.recoverAbandonedOrdinaryWireHistory.
    package func recoverAbandonedOrdinaryWireHistory(
        owner: OrdinaryStoredHistoryOwner, assistantID: String, attemptID: UUID,
        expectedRevision: Int, expectedStorage: LocalCommandStorageStamp,
        confirmedNoLiveAttempt: Bool
    ) async throws -> OrdinaryWireLedgerToken {
        try Task.checkCancellation()
        let manager = db
        return try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    continuation.resume(returning: try manager.recoverAbandonedOrdinaryWireHistory(
                        owner: owner, assistantID: assistantID, attemptID: attemptID,
                        expectedRevision: expectedRevision, expectedStorage: expectedStorage,
                        confirmedNoLiveAttempt: confirmedNoLiveAttempt))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Only attempt-tagged full assistant snapshots may pass the SQL fence.
    /// A stale coalesced callback cannot re-open a finished row or overwrite
    /// a same-row replacement. Returns only after transaction commit.
    /// - Input: Exact assistant snapshot, captured attempt and monotonically increasing body revision.
    /// - Output: True only for a committed typed owner-fenced write.
    /// - What: Save raw assistant content and parts through the exact transaction, never generic fallback.
    /// - Dependencies: DatabaseManager.saveOrdinaryWireMessage, wireBlob.
    package func saveOrdinaryWireMessage(_ message: Message, owner: OrdinaryStoredHistoryOwner,
                                         attemptID: UUID, expectedStorage: LocalCommandStorageStamp, bodyRevision: Int) -> Bool {
        do {
            try db.saveOrdinaryWireMessage(message, owner: owner, attemptID: attemptID,
                expectedStorage: expectedStorage, bodyRevision: bodyRevision, saveParts: { connection in
                    for (index, part) in message.parts.enumerated() {
                        try self.saveMessagePart(part, messageId: message.id, sequenceOrder: index) {
                            id, mid, kind, content, name, arguments, result, callID, order in
                            try connection.run("""
                                INSERT INTO message_parts(id,message_id,type,content,tool_name,tool_args,
                                    tool_result,tool_call_id,sequence_order)
                                VALUES(CAST(? AS TEXT),CAST(? AS TEXT),CAST(? AS TEXT),CAST(? AS TEXT),
                                    CAST(? AS TEXT),CAST(? AS TEXT),CAST(? AS TEXT),CAST(? AS TEXT),?)
                                """, Self.wireBlob(id), Self.wireBlob(mid), Self.wireBlob(kind), Self.wireBlob(content),
                                Self.wireBlob(name), Self.wireBlob(arguments), Self.wireBlob(result), Self.wireBlob(callID), Int64(order))
                        }
                    }
                })
            return true
        } catch {
            // Keep failures explicit to the caller; do not log raw payloads or
            // silently fall back to the generic writer.
            return false
        }
    }

    /// - Input: Optional exact UTF-8 text value.
    /// - Output: Nil or exact SQLite Blob.
    /// - What: Bind through CAST AS TEXT so embedded NUL remains unchanged.
    /// - Dependencies: Foundation UTF-8, SQLite.Blob.
    fileprivate static func wireBlob(_ value: String?) -> Blob? {
        value.map { Blob(bytes: Array($0.utf8)) }
    }
}

extension DatabaseManager {
    /// - Input: Full assistant snapshot under the current attempt, exact storage stamp and part saver.
    /// - Output: Void only after a committed fenced mutation, otherwise throws.
    /// - What: Preserve byte-exact fields, reject stale and finished writes, update the owning session aggregate.
    /// - Dependencies: currentWireLedger, withOrdinaryWirePermit, SQLite CAS.
    fileprivate func saveOrdinaryWireMessage(
        _ message: Message, owner: OrdinaryStoredHistoryOwner, attemptID: UUID,
        expectedStorage: LocalCommandStorageStamp, bodyRevision: Int, saveParts: (Connection) throws -> Void
    ) throws {
        guard bodyRevision >= 0, message.role == .assistant, message.litePartRecordIDs == nil,
            message.liteToolResultSnapshotID == nil, message.toolResultMeta.isEmpty
        else { throw OrdinaryWireLedgerError.bodyWriteDenied }
        let metadata = MessageMetadataCodec.encode(sendInfo: message.sendInfo, contextSummary: message.contextSummary,
            wasInterrupted: message.wasInterrupted, recordedLocalPreparationAttempts: message.recordedLocalPreparationAttempts,
            directWaitingProviderText: message.role == .assistant ? message.directWaitingProviderText : nil)
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try connection.transaction(.immediate) {
                try requireWireStorage(expectedStorage, on: connection)
                guard let ledger = try currentWireLedger(connection, assistantID: message.id),
                      ledger.turn.owner.attemptID == attemptID, ledger.writerEpoch == expectedStorage.generation.ordinaryWriterEpoch
                else { throw OrdinaryWireLedgerError.staleAttempt }
                let pair = try wireOwnedPair(connection, owner: owner,
                    userID: ledger.turn.owner.userID, assistantID: message.id)
                guard matchesPair(ledger, pair: pair), bodyRevision > ledger.bodyRevision
                else { throw OrdinaryWireLedgerError.staleAttempt }
                guard (ledger.turn.state == .inFlight) != message.isFinished,
                      message.wasInterrupted == (ledger.turn.state == .interrupted)
                else { throw OrdinaryWireLedgerError.bodyWriteDenied }
                // Retry claims reset the old display atomically with retirement.
                // No presentation callback is allowed to reopen a finished row.
                guard !pair.finished else { throw OrdinaryWireLedgerError.bodyWriteDenied }
                try withOrdinaryWirePermit(connection, assistantID: message.id, attemptID: attemptID) {
                    let usage = message.usage
                    try connection.run("""
                        UPDATE messages SET content=CAST(? AS TEXT),reasoning=CAST(? AS TEXT),is_finished=?,metadata=CAST(? AS TEXT),
                          model_id=CAST(? AS TEXT),provider_id=CAST(? AS TEXT),prompt_tokens=?,completion_tokens=?,cost_usd=?
                        WHERE rowid=? AND id=? COLLATE BINARY AND session_id=? COLLATE BINARY AND role='assistant'
                        """, DatabaseBridge.wireBlob(message.content),
                        DatabaseBridge.wireBlob(message.reasoning.isEmpty ? nil : message.reasoning),
                        message.isFinished ? Int64(1) : Int64(0), DatabaseBridge.wireBlob(metadata),
                        DatabaseBridge.wireBlob(usage?.modelID), DatabaseBridge.wireBlob(usage?.providerID),
                        usage.map { Int64($0.promptTokens) }, usage.map { Int64($0.completionTokens) }, usage?.costUSD,
                        pair.assistantRowID, message.id, owner.sessionID)
                    guard connection.changes == 1 else { throw OrdinaryWireLedgerError.bodyWriteDenied }
                    try connection.run("DELETE FROM message_parts WHERE message_id=? COLLATE BINARY", message.id)
                    try saveParts(connection)
                    let updated = Int64(Date().timeIntervalSince1970)
                    try connection.run("UPDATE sessions SET updated_at=? WHERE id=? COLLATE BINARY",
                                       updated, owner.sessionID)
                    if usage != nil || pair.hadUsage {
                        try connection.run("""
                            UPDATE sessions SET tokens_used=(SELECT COALESCE(SUM(COALESCE(prompt_tokens,0)
                              +COALESCE(completion_tokens,0)),0) FROM messages WHERE session_id=? COLLATE BINARY AND role='assistant'),
                              cost_usd=(SELECT COALESCE(SUM(COALESCE(cost_usd,0.0)),0.0)
                              FROM messages WHERE session_id=? COLLATE BINARY AND role='assistant')
                            WHERE id=? COLLATE BINARY
                            """, owner.sessionID, owner.sessionID, owner.sessionID)
                    }
                }
                try connection.run("""
                    UPDATE ordinary_wire_ledger SET body_revision=?
                    WHERE assistant_id=? AND attempt_id=? AND revision=? AND body_revision=? AND is_current=1
                    """, Int64(bodyRevision), message.id, attemptID.uuidString,
                    Int64(ledger.revision), Int64(ledger.bodyRevision))
                guard connection.changes == 1 else { throw OrdinaryWireLedgerError.staleAttempt }
                try requireWireStorage(expectedStorage, on: connection)
            }
        }
    }
}

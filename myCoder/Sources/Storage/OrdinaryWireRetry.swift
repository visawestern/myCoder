import Foundation
import CryptoKit
import SQLite
import MyCoderCore

/// Complete previous raw presentation, saved before same-row reuse.
/// Storage-only fields are not promoted to provider dialogue.
package struct OrdinaryRetiredWirePresentation: Codable, Sendable {
    package struct Part: Codable, Sendable {
        let id: String
        let messageID: String
        let kind: String
        let content: String?
        let toolName: String?
        let toolArgs: String?
        let toolResult: String?
        let toolCallID: String?
        let sequence: Int

        init(_ record: MessagePartRecord) {
            id = record.id
            messageID = record.messageId
            kind = record.type
            content = record.content
            toolName = record.toolName
            toolArgs = record.toolArgs
            toolResult = record.toolResult
            toolCallID = record.toolCallId
            sequence = record.sequenceOrder
        }
    }

    package let body: String
    package let parts: [Part]
    let reasoning: String?
    let metadata: String?
    let modelID: String?
    let providerID: String?
    let promptTokens: Int64?
    let completionTokens: Int64?
    let costUSD: Double?
    let isStreaming: Bool

    /// - Input: Exact archived assistant ID and prior raw parts.
    /// - Output: Whether all recorded part identities/orders belong to the assistant.
    /// - What: Reject foreign, duplicate or malformed retired presentation evidence.
    /// - Dependencies: UTF-8 byte equality, Set.
    func validatesOwner(assistantID: String) -> Bool {
        var seen = Set<Data>()
        var lastSequence: Int?
        for part in parts {
            guard !part.id.isEmpty, !part.id.utf8.contains(0),
                  part.messageID.utf8.elementsEqual(assistantID.utf8),
                  seen.insert(Data(part.id.utf8)).inserted,
                  lastSequence.map({ part.sequence >= $0 }) ?? true
            else { return false }
            lastSequence = part.sequence
        }
        return true
    }
}

struct OrdinaryRetiredWirePayload: Codable {
    let turn: OrdinaryWireHistory.Turn
    let retiredPresentation: OrdinaryRetiredWirePresentation
}

/// Opaque fresh read of the inactive source; no ability to run tools or to
/// retry automatically. An ordinary new-row proof alone cannot retire it.
package struct OrdinaryWireRetryProof: Sendable {
    package let authoredProof: OrdinaryWireAuthoredProof
    let priorAttemptID: UUID
    let priorIncarnation: UUID
    let priorRevision: Int
    let priorBodyRevision: Int
    let priorPresentationHash: Data

    /// - Input: Fresh candidate authored proof.
    /// - Output: Exact equality of captured source, row IDs, generation, prepared user and known notices.
    /// - What: Reject mixing pieces of separate retry preparations.
    /// - Dependencies: OrdinaryWireAuthoredProof, UTF-8 bytes.
    func matchesAuthored(_ other: OrdinaryWireAuthoredProof) -> Bool {
        let a = authoredProof
        return a.owner == other.owner && a.storage == other.storage
            && a.userID.utf8.elementsEqual(other.userID.utf8)
            && a.assistantID.utf8.elementsEqual(other.assistantID.utf8)
            && a.userRowID == other.userRowID && a.assistantRowID == other.assistantRowID
            && a.authoredHash == other.authoredHash && a.preparedUserHash == other.preparedUserHash
            && a.placeholderBody.utf8.elementsEqual(other.placeholderBody.utf8)
            && a.knownNotices.count == other.knownNotices.count
            && zip(a.knownNotices, other.knownNotices).allSatisfy { left, right in
                left.rowID.utf8.elementsEqual(right.rowID.utf8) && left.content.utf8.elementsEqual(right.content.utf8)
            }
    }
}

extension DatabaseManager {
    /// Explicitly authorize nothing by reading. Caller must already know the
    /// prior attempt is inactive; no recycled token or previous generation
    /// can admit a same-row retry. Caller also supplies the newly prepared user.
    /// - Input: Explicit inactive prior attempt, raw source, new prepared user and exact expected storage.
    /// - Output: Fresh opaque proof of unchanged prior terminal row and presentation.
    /// - What: Verify original author and prior incarnation/revision under one owner-scoped transaction.
    /// - Dependencies: wireOwnedPair, readRetiredWirePresentation, requireWireStorage.
    package func prepareOrdinaryWireRetryProof(
        owner: OrdinaryStoredHistoryOwner, assistantID: String, priorAttemptID: UUID,
        expectedRevision: Int, expectedBodyRevision: Int, expectedStorage: LocalCommandStorageStamp,
        currentUser: OrdinaryWireHistory.CurrentUser, rawAuthoredText: String,
        knownNotices: [OrdinaryStoredHistoryProjection.ExpectedNotice],
        confirmedNoLiveAttempt: Bool
    ) throws -> OrdinaryWireRetryProof {
        guard confirmedNoLiveAttempt else { throw OrdinaryWireLedgerError.requiresConfirmedRecovery }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var proof: OrdinaryWireRetryProof?
            try connection.transaction(.deferred) {
                try requireWireStorage(expectedStorage, on: connection)
                guard currentUser.sessionID.utf8.elementsEqual(owner.sessionID.utf8),
                      let previous = try currentWireLedger(connection, assistantID: assistantID),
                      previous.turn.owner.attemptID == priorAttemptID, previous.turn.state != .inFlight,
                      previous.revision == expectedRevision, previous.bodyRevision == expectedBodyRevision,
                      previous.turn.owner.userID.utf8.elementsEqual(currentUser.rowID.utf8)
                else { throw OrdinaryWireLedgerError.staleAttempt }
                let pair = try wireOwnedPair(connection, owner: owner, userID: currentUser.rowID,
                                             assistantID: assistantID, includeAssistantParts: true)
                guard matchesPair(previous, pair: pair), pair.finished,
                      pair.authoredBody.utf8.elementsEqual(rawAuthoredText.utf8)
                else { throw OrdinaryWireLedgerError.invalidOwner }
                let authored = OrdinaryWireAuthoredProof(owner: owner, storage: expectedStorage,
                    userID: currentUser.rowID, assistantID: assistantID, userRowID: pair.userRowID,
                    assistantRowID: pair.assistantRowID, authoredHash: pair.authoredHash,
                    preparedUserHash: try OrdinaryWireLedgerCodec.preparedUserHash(currentUser.content),
                    placeholderBody: pair.body, knownNotices: knownNotices)
                try verifyOrdinaryWireClaimSuffix(connection, owner: owner, proof: authored)
                let presentation = try readRetiredWirePresentation(connection, pair: pair, assistantID: assistantID)
                proof = .init(authoredProof: authored, priorAttemptID: priorAttemptID,
                    priorIncarnation: previous.incarnation, priorRevision: expectedRevision,
                    priorBodyRevision: expectedBodyRevision, priorPresentationHash: try Self.presentationHash(presentation))
                try requireWireStorage(expectedStorage, on: connection)
            }
            guard let proof else { throw OrdinaryWireLedgerError.invalidLedger }
            return proof
        }
    }

    /// - Input: Exact owned terminal pair and connection.
    /// - Output: All previous raw body/parts/metadata/usage fields.
    /// - What: Capture the full old presentation before row reuse, without interpreting it as authority.
    /// - Dependencies: SQLite raw fields, wireOptionalText.
    func readRetiredWirePresentation(_ connection: Connection, pair: OrdinaryWireOwnedPair,
                                     assistantID: String) throws -> OrdinaryRetiredWirePresentation {
        let rows = try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT CAST(metadata AS BLOB),CAST(model_id AS BLOB),CAST(provider_id AS BLOB),
                   prompt_tokens,completion_tokens,cost_usd,is_streaming
            FROM messages WHERE rowid=? AND id=? COLLATE BINARY AND role='assistant' AND is_finished=1
            """, pair.assistantRowID, assistantID))
        guard pair.finished, rows.count == 1, let row = rows.first, row.count == 7,
              row[3] == nil || row[3] is Int64, row[4] == nil || row[4] is Int64,
              row[5] == nil || row[5] is Double, let streaming = row[6] as? Int64, streaming == 0 || streaming == 1
        else { throw OrdinaryWireLedgerError.invalidLedger }
        let archived = OrdinaryRetiredWirePresentation(body: pair.body, parts: pair.assistantParts.map(OrdinaryRetiredWirePresentation.Part.init),
            reasoning: pair.reasoning, metadata: try wireOptionalText(row[0]), modelID: try wireOptionalText(row[1]),
            providerID: try wireOptionalText(row[2]), promptTokens: row[3] as? Int64,
            completionTokens: row[4] as? Int64, costUSD: row[5] as? Double, isStreaming: streaming == 1)
        return archived
    }

    /// - Input: Typed raw retired presentation.
    /// - Output: SHA256 identity of its exact deterministic bytes.
    /// - What: Bind physical row content to the fresh retry proof before atomic replacement.
    /// - Dependencies: OrdinaryWireLedgerCodec.encode, SHA256.
    static func presentationHash(_ archived: OrdinaryRetiredWirePresentation) throws -> Data {
        Data(SHA256.hash(data: try OrdinaryWireLedgerCodec.encode(archived)))
    }

    /// Within the claim transaction, after the previous wire/presentation was
    /// archived and the new attempt installed. No crash window with an old
    /// finished display and a new in-flight ledger.
    /// - Input: Owner-bound exact previous pair, new current attempt and existing claim transaction.
    /// - Output: Void after old display reset and owning usage aggregate update.
    /// - What: Reset only after prior wire+raw presentation archived and successor claimed atomically.
    /// - Dependencies: withOrdinaryWirePermit, SQLite exact row update.
    func resetOrdinaryRetryPresentation(_ connection: Connection, pair: OrdinaryWireOwnedPair,
                                        owner: OrdinaryStoredHistoryOwner, attempt: OrdinaryWireHistory.Owner) throws {
        try withOrdinaryWirePermit(connection, assistantID: attempt.assistantID, attemptID: attempt.attemptID) {
            try connection.run("""
                UPDATE messages SET content='',reasoning=NULL,is_finished=0,is_streaming=0,metadata=NULL,
                  model_id=NULL,provider_id=NULL,prompt_tokens=NULL,completion_tokens=NULL,cost_usd=NULL
                WHERE rowid=? AND id=? COLLATE BINARY AND session_id=? COLLATE BINARY AND role='assistant' AND is_finished=1
                """, pair.assistantRowID, attempt.assistantID, owner.sessionID)
            guard connection.changes == 1 else { throw OrdinaryWireLedgerError.staleAttempt }
            try connection.run("DELETE FROM message_parts WHERE message_id=? COLLATE BINARY", attempt.assistantID)
            try connection.run("""
                UPDATE sessions SET
                    updated_at=?,
                    tokens_used=(SELECT COALESCE(SUM(COALESCE(prompt_tokens,0)+COALESCE(completion_tokens,0)),0)
                        FROM messages WHERE session_id=? COLLATE BINARY AND role='assistant'),
                    cost_usd=(SELECT COALESCE(SUM(COALESCE(cost_usd,0.0)),0.0)
                        FROM messages WHERE session_id=? COLLATE BINARY AND role='assistant')
                WHERE id=? COLLATE BINARY
                """, Int64(Date().timeIntervalSince1970), owner.sessionID, owner.sessionID, owner.sessionID)
            guard connection.changes == 1 else { throw OrdinaryWireLedgerError.invalidOwner }
        }
    }
}

import Foundation
import SQLite
import MyCoderCore

/// One committed new saved-chat human row, not a queue or execution grant.
/// File references still belong to the existing live handoff; this receipt
/// covers the initial stored body and display text/image parts only.
package struct QueuedHumanAppendReceipt: Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let messageID: String
    package let rowID: Int64
    package let storedCountBeforeAppend: Int
    package let authoredHash: Data

    fileprivate init(owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp,
                     messageID: String, rowID: Int64, storedCountBeforeAppend: Int, authoredHash: Data) {
        self.owner = owner
        self.storage = storage
        self.messageID = messageID
        self.rowID = rowID
        self.storedCountBeforeAppend = storedCountBeforeAppend
        self.authoredHash = authoredHash
    }
}

package enum QueuedHumanAppendError: Error, Equatable {
    case invalidNewHuman, staleOwner, unresolvedPredecessor, rowAlreadyExists, invalidCommit
}

extension DatabaseBridge {
    /// - Input: initial human row and already captured exact saved-chat scope.
    /// - Output: receipt only after one immediate SQLite transaction commits.
    /// - What: refuse old/colliding rows, changed storage and unresolved prior
    ///   ordinary actions; insert exact body and ordered text/image parts once.
    /// - Dependencies: existing owner/storage fences, metadata/part writer.
    package func commitNewQueuedHuman(_ message: Message, scope: OrdinaryStoredHistoryScope,
        composerOwner: ComposerLaunchStorageWitness? = nil) throws -> QueuedHumanAppendReceipt {
        guard message.role == .user, !message.isStreaming, !message.wasInterrupted,
              message.reasoning.isEmpty, message.usage == nil, message.sendInfo?.pointRequest == nil,
              !message.id.isEmpty, !message.id.utf8.contains(0),
              message.parts.allSatisfy({ part in
                  switch part { case .text, .image: return true
                  default: return false }
              }) else { throw QueuedHumanAppendError.invalidNewHuman }
        let owner = scope.owner
        guard !owner.sessionID.isEmpty, !owner.storedProjectID.isEmpty,
              [owner.sessionID, owner.storedProjectID, owner.storedDirectory].allSatisfy({ !$0.utf8.contains(0) })
        else { throw QueuedHumanAppendError.staleOwner }
        let metadata = MessageMetadataCodec.encode(sendInfo: message.sendInfo, contextSummary: message.contextSummary)
        if message.sendInfo != nil, metadata == nil { throw QueuedHumanAppendError.invalidNewHuman }
        return try db.lifecycleLock.withLock {
            guard let connection = db.db else { throw DatabaseError.notInitialized }
            var receipt: QueuedHumanAppendReceipt?
            try connection.transaction(.immediate) {
                try db.requireWireStorage(scope.storage, on: connection)
                try verifyQueuedHumanOwner(owner, connection: connection)
                if let composerOwner {
                    guard try db.matchesComposerLaunchStorage(composerOwner, owner: owner, on: connection)
                    else { throw QueuedHumanAppendError.staleOwner }
                }
                guard try connection.scalar(DatabaseManager.unsettledOrdinaryWireHeaderSQL, owner.sessionID) == nil
                else { throw QueuedHumanAppendError.unresolvedPredecessor }
                guard try connection.scalar("SELECT 1 FROM main.messages WHERE id=? COLLATE BINARY", message.id) == nil
                else { throw QueuedHumanAppendError.rowAlreadyExists }
                guard let count = try connection.scalar("SELECT COUNT(*) FROM main.messages WHERE session_id=? COLLATE BINARY",
                    owner.sessionID) as? Int64, let countBefore = Int(exactly: count)
                else { throw QueuedHumanAppendError.invalidCommit }
                let now = Int64(Date().timeIntervalSince1970)
                try connection.run("""
                    INSERT INTO main.messages(id,session_id,role,content,created_at,is_finished,is_streaming,metadata)
                    VALUES(?,?,'user',CAST(? AS TEXT),?,?,0,CAST(? AS TEXT))
                    """, message.id, owner.sessionID, Blob(bytes: Array(message.content.utf8)), now,
                    Int64(message.isFinished ? 1 : 0), metadata.map { Blob(bytes: Array($0.utf8)) })
                let parts = try insertQueuedHumanParts(message, connection: connection)
                try connection.run("UPDATE main.sessions SET updated_at=? WHERE id=? COLLATE BINARY",
                                   now, owner.sessionID)
                guard connection.changes == 1,
                      let rowID = try connection.scalar("SELECT rowid FROM main.messages WHERE id=? COLLATE BINARY",
                        message.id) as? Int64 else { throw QueuedHumanAppendError.invalidCommit }
                try verifyQueuedHumanOwner(owner, connection: connection)
                if let composerOwner {
                    guard try db.matchesComposerLaunchStorage(composerOwner, owner: owner, on: connection)
                    else { throw QueuedHumanAppendError.staleOwner }
                }
                try verifyQueuedHumanStoredBytes(message, owner: owner, rowID: rowID, createdAtSeconds: now,
                    metadata: metadata, parts: parts, connection: connection)
                try db.requireWireStorage(scope.storage, on: connection)
                receipt = .init(owner: owner, storage: scope.storage, messageID: message.id, rowID: rowID,
                    storedCountBeforeAppend: countBefore, authoredHash: OrdinaryWireLedgerCodec.authoredHash(
                        body: message.content, parts: parts))
            }
            guard let receipt else { throw QueuedHumanAppendError.invalidCommit }
            return receipt
        }
    }

    /// - Input: captured byte-exact owner and transaction connection.
    /// - Output: void only for the exact current persisted chat.
    /// - What: no current selected-workspace fallback or profile lookup.
    /// - Dependencies: SQLite binary equality.
    private func verifyQueuedHumanOwner(_ owner: OrdinaryStoredHistoryOwner, connection: Connection) throws {
        guard try connection.scalar("""
            SELECT 1 FROM main.sessions WHERE id=? COLLATE BINARY
              AND project_id=? COLLATE BINARY AND directory=? COLLATE BINARY
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory) as? Int64 == 1
        else { throw QueuedHumanAppendError.staleOwner }
    }

    /// - Input: exact fresh display text/image parts.
    /// - Output: actual inserted storage part identities, preserving bytes.
    /// - What: reuse existing part encoding and INSERT only on the same handle.
    /// - Dependencies: saveMessagePart and SQLite.
    private func insertQueuedHumanParts(_ message: Message, connection: Connection) throws -> [MessagePartRecord] {
        var stored: [MessagePartRecord] = []
        for (index, part) in message.parts.enumerated() {
            try saveMessagePart(part, messageId: message.id, sequenceOrder: index) {
                id, messageID, type, content, name, args, result, callID, order in
                guard !id.isEmpty, !id.utf8.contains(0), let content,
                      name == nil, args == nil, result == nil, callID == nil
                else { throw QueuedHumanAppendError.invalidNewHuman }
                try connection.run("""
                    INSERT INTO main.message_parts(id,message_id,type,content,sequence_order)
                    VALUES(?,?,?,CAST(? AS TEXT),?)
                    """, id, messageID, type, Blob(bytes: Array(content.utf8)), Int64(order))
                stored.append(.init(id: id, messageId: messageID, type: type, content: content, sequenceOrder: order))
            }
        }
        return stored
    }

    /// - Input: expected initial owner, row, metadata and exact inserted parts.
    /// - Output: void only when actual persisted initial values match.
    /// - What: verify owner/role, nonstreaming, finished, payload bytes, metadata and
    ///   absence of assistant data before issuing the commit receipt.
    /// - Dependencies: SQLite binary reads and existing content encoder.
    private func verifyQueuedHumanStoredBytes(_ message: Message, owner: OrdinaryStoredHistoryOwner,
                                              rowID: Int64, createdAtSeconds: Int64, metadata: String?,
                                              parts: [MessagePartRecord], connection: Connection) throws {
        let statement = try connection.prepare("""
            SELECT rowid,CAST(session_id AS BLOB),CAST(role AS BLOB),CAST(content AS BLOB),
              is_finished,is_streaming,CAST(metadata AS BLOB),metadata IS NULL,
              typeof(id)='text' AND typeof(session_id)='text' AND typeof(role)='text'
                AND typeof(content)='text' AND typeof(is_finished)='integer'
                AND typeof(is_streaming)='integer' AND (metadata IS NULL OR typeof(metadata)='text'),
              reasoning IS NULL AND model_id IS NULL AND provider_id IS NULL
                AND prompt_tokens IS NULL AND completion_tokens IS NULL AND cost_usd IS NULL, created_at
            FROM main.messages WHERE id=? COLLATE BINARY
            """, message.id)
        guard let row = try statement.failableNext(), row.count == 11,
              rowID > 0, row[0] as? Int64 == rowID, row[10] as? Int64 == createdAtSeconds,
              let actualOwner = row[1] as? Blob, Data(actualOwner.bytes) == Data(owner.sessionID.utf8),
              let role = row[2] as? Blob, Data(role.bytes) == Data("user".utf8),
              let body = row[3] as? Blob, Data(body.bytes) == Data(message.content.utf8),
              row[4] as? Int64 == Int64(message.isFinished ? 1 : 0), row[5] as? Int64 == 0,
              row[7] as? Int64 == Int64(metadata == nil ? 1 : 0),
              row[8] as? Int64 == 1, row[9] as? Int64 == 1,
              (row[6] as? Blob).map({ Data($0.bytes) }) == metadata.map({ Data($0.utf8) }),
              try statement.failableNext() == nil else { throw QueuedHumanAppendError.invalidCommit }
        let rows = try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT CAST(id AS BLOB),CAST(type AS BLOB),CAST(content AS BLOB),sequence_order,
              typeof(id)='text' AND typeof(message_id)='text' AND typeof(type)='text' AND typeof(content)='text',
              tool_name IS NULL AND tool_args IS NULL AND tool_result IS NULL AND tool_call_id IS NULL
            FROM main.message_parts WHERE message_id=? COLLATE BINARY ORDER BY sequence_order,id COLLATE BINARY
            """, message.id))
        guard rows.count == parts.count else { throw QueuedHumanAppendError.invalidCommit }
        for (row, part) in zip(rows, parts) {
            guard row.count == 6, row[4] as? Int64 == 1, row[5] as? Int64 == 1,
                  let id = row[0] as? Blob, let type = row[1] as? Blob, let content = row[2] as? Blob,
                  Data(id.bytes) == Data(part.id.utf8), Data(type.bytes) == Data(part.type.utf8),
                  part.content.map({ Data($0.utf8) }) == Data(content.bytes),
                  row[3] as? Int64 == Int64(part.sequenceOrder) else { throw QueuedHumanAppendError.invalidCommit }
        }
    }
}

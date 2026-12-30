import Foundation
import SQLite

/// Byte-exact keys from the already selected, locally persisted chat. This
/// value is a read constraint, not permission to select or act in a chat.
package struct OrdinaryStoredHistoryOwner: Equatable, Sendable {
    package let sessionID: String
    package let storedProjectID: String
    package let storedDirectory: String

    package init(sessionID: String, storedProjectID: String, storedDirectory: String) {
        self.sessionID = sessionID
        self.storedProjectID = storedProjectID
        self.storedDirectory = storedDirectory
    }

    package static func == (left: Self, right: Self) -> Bool {
        left.sessionID.utf8.elementsEqual(right.sessionID.utf8)
            && left.storedProjectID.utf8.elementsEqual(right.storedProjectID.utf8)
            && left.storedDirectory.utf8.elementsEqual(right.storedDirectory.utf8)
    }

    fileprivate var isValid: Bool {
        !sessionID.isEmpty && !storedProjectID.isEmpty
            && [sessionID, storedProjectID, storedDirectory].allSatisfy { !$0.utf8.contains(0) }
    }
}

/// Exact persisted records, not rendered UI parts or reconstructed provider
/// rounds. An empty tool result is distinct from one not recorded.
package struct OrdinaryStoredHistoryEntry: Sendable {
    package let record: MessageRecord
    package let createdAtSeconds: Int64
    package let rowID: Int64
    package fileprivate(set) var parts: [MessagePartRecord] = []
}

/// One coherent SQLite snapshot. Recheck the captured live visit before
/// applying it to a send; neither this snapshot nor its stamp grants authority.
package struct OrdinaryStoredHistorySnapshot: Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let entries: [OrdinaryStoredHistoryEntry]
    package let recordedTurns: [OrdinaryRecordedWireLedger]
    package let rejectedRecordedTurns: [OrdinaryRejectedWireLedger]
    package let includesOrdinaryWireLedger: Bool
}

package enum OrdinaryStoredHistoryReadError: Error, Equatable {
    case invalidOwner
    case ownerNotFound
    case storageChanged
    case invalidRecord
}

extension DatabaseBridge {
    /// Reads complete persisted history for a captured exact owner, returning
    /// failure rather than a plausible empty or truncated result if SQL fails.
    /// - Input: Exact saved owner, storage generation and schema cookie.
    /// - Output: Complete ordered rows and tool parts, or explicit failure.
    /// - What: Forward a full stored chat read without using the lazy presentation feed.
    /// - Dependencies: DatabaseManager.readOrdinaryStoredHistory.
    package func readOrdinaryStoredHistory(
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
        includeOrdinaryWireLedger: Bool = false
    ) throws -> OrdinaryStoredHistorySnapshot {
        try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: expectedStorage,
                                         includeOrdinaryWireLedger: includeOrdinaryWireLedger)
    }
}

extension DatabaseManager {
    /// Two indexed history SELECTs in a deferred snapshot: message rows once,
    /// then full parts joined to that exact session. No cap, lite hydration,
    /// global tool-call lookup, body duplication, N+1, repair or deletion.
    /// - Input: Exact saved chat identity and prepared storage stamp.
    /// - Output: Coherent ordered message/part snapshot or a thrown failure.
    /// - What: Read both indexed raw history projections inside one SQLite snapshot.
    /// - Dependencies: OrdinaryStoredHistorySQL, requireOrdinaryStorage.
    package func readOrdinaryStoredHistory(
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
        includeOrdinaryWireLedger: Bool = false
    ) throws -> OrdinaryStoredHistorySnapshot {
        guard owner.isValid else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        guard let connection = db else { throw DatabaseError.notInitialized }
        guard preparedReceipt(for: connection) == expectedStorage.generation else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }

        var snapshot: OrdinaryStoredHistorySnapshot?
        try connection.transaction(.deferred) {
            snapshot = try readOrdinaryStoredHistoryInTransaction(connection, owner: owner,
                expectedStorage: expectedStorage, includeOrdinaryWireLedger: includeOrdinaryWireLedger)
        }
        try requireOrdinaryStorage(expectedStorage, on: connection)
        guard let snapshot else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return snapshot
    }

    /// - Input: Existing exact SQLite transaction, saved owner and prepared stamp.
    /// - Output: Complete owner-scoped raw rows and optional typed ledger evidence.
    /// - What: Reuse one coherent SQL snapshot inside archive reservation CAS without nested transactions.
    /// - Dependencies: OrdinaryStoredHistorySQL, readOrdinaryWireEvidence, requireOrdinaryStorage.
    func readOrdinaryStoredHistoryInTransaction(
        _ connection: Connection, owner: OrdinaryStoredHistoryOwner,
        expectedStorage: LocalCommandStorageStamp, includeOrdinaryWireLedger: Bool
    ) throws -> OrdinaryStoredHistorySnapshot {
        try requireOrdinaryStorage(expectedStorage, on: connection)
        try OrdinaryStoredHistorySQL.requireOwner(owner, on: connection)
        let entries = try OrdinaryStoredHistorySQL.readEntries(owner, on: connection)
        var evidence: [OrdinaryRecordedWireLedger] = []
        var rejected: [OrdinaryRejectedWireLedger] = []
        if includeOrdinaryWireLedger {
            let read = try readOrdinaryWireEvidence(connection, owner: owner, entries: entries)
            evidence = read.valid
            rejected = read.rejected
        }
        try requireOrdinaryStorage(expectedStorage, on: connection)
        return .init(owner: owner, storage: expectedStorage, entries: entries,
                     recordedTurns: evidence, rejectedRecordedTurns: rejected, includesOrdinaryWireLedger: includeOrdinaryWireLedger)
    }

    // A safety hold reads only the durable SQL header, never the captured
    // wire JSON, old tool output, attachments or messages. Even stale authored
    // or directory evidence for this exact session must not hide an in-flight
    // current attempt. The ordinary full-history path separately validates payloads.
    static let unsettledOrdinaryWireHeaderSQL = """
        SELECT 1 FROM main.ordinary_wire_ledger INDEXED BY ordinary_wire_session
        WHERE session_id=? COLLATE BINARY AND (
            typeof(is_current)<>'integer' OR is_current NOT IN (0,1)
            OR (is_current=1 AND (typeof(state)<>'text'
                OR state NOT IN ('inFlight','completed','interrupted','failed')
                OR state='inFlight' COLLATE BINARY))
        ) LIMIT 1
        """

    /// - Input: exact saved chat owner and prepared storage stamp.
    /// - Output: true when a current ordinary ledger header is unresolved/invalid; explicit failure on stale owner/storage.
    /// - What: one indexed same-session metadata read, no payload or history projection, no mutation or repair.
    /// - Dependencies: lifecycleLock, requireOrdinaryStorage, OrdinaryStoredHistorySQL.requireOwner.
    package func hasUnsettledOrdinaryWireAttempt(owner: OrdinaryStoredHistoryOwner,
                                                expectedStorage: LocalCommandStorageStamp) throws -> Bool {
        guard owner.isValid else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try requireOrdinaryStorage(expectedStorage, on: connection)
            var held = false
            try connection.transaction(.deferred) {
                try requireOrdinaryStorage(expectedStorage, on: connection)
                try OrdinaryStoredHistorySQL.requireOwner(owner, on: connection)
                held = try connection.scalar(Self.unsettledOrdinaryWireHeaderSQL, owner.sessionID) != nil
            }
            try requireOrdinaryStorage(expectedStorage, on: connection)
            return held
        }
    }

    /// - Input: exact captured session/project/directory and prepared schema stamp.
    /// - Output: saved raw mode, nil for a genuinely inherited mode, or explicit denial.
    /// - What: read one owned session field without selected-chat inference or DDL.
    /// - Dependencies: lifecycleLock, BINARY SQLite identity and requireOrdinaryStorage.
    package func readOrdinaryHistoryContextMode(owner: OrdinaryStoredHistoryOwner,
                                                 expectedStorage: LocalCommandStorageStamp) throws -> String? {
        guard owner.isValid else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try requireOrdinaryStorage(expectedStorage, on: connection)
            var mode: String?
            try connection.transaction(.deferred) {
                try requireOrdinaryStorage(expectedStorage, on: connection)
                let statement = try connection.prepare("""
                    SELECT CAST(context_mode AS BLOB)
                    FROM sessions WHERE id = ? COLLATE BINARY AND project_id = ? COLLATE BINARY
                      AND directory = ? COLLATE BINARY AND typeof(id) = 'text'
                      AND typeof(project_id) = 'text' AND typeof(directory) = 'text'
                      AND typeof(context_mode) IN ('text', 'null')
                    """, owner.sessionID, owner.storedProjectID, owner.storedDirectory)
                guard let row = try statement.failableNext() else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
                guard row.count == 1, try statement.failableNext() == nil else {
                    throw OrdinaryStoredHistoryReadError.invalidRecord
                }
                if let value = row[0] {
                    guard let blob = value as? Blob, let text = String(bytes: blob.bytes, encoding: .utf8),
                          text.utf8.elementsEqual(blob.bytes), !blob.bytes.contains(0)
                    else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                    mode = text
                }
            }
            try requireOrdinaryStorage(expectedStorage, on: connection)
            return mode
        }
    }

    /// A startup receipt rejects a replaced connection; the cookie also
    /// rejects a same-handle schema reset. No ownership or visit inference.
    /// - Input: Expected prepared connection receipt/cookie and actual connection.
    /// - Output: Void or storageChanged.
    /// - What: Reject a disconnected, replaced or re-schematized handle.
    /// - Dependencies: preparedReceipt, SQLite schema_version.
    private func requireOrdinaryStorage(
        _ expected: LocalCommandStorageStamp, on connection: Connection
    ) throws {
        guard preparedReceipt(for: connection) == expected.generation,
              try connection.scalar("PRAGMA schema_version") as? Int64 == expected.schemaVersion,
              preparedReceipt(for: connection) == expected.generation else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }
    }
}

private enum OrdinaryStoredHistorySQL {
    /// - Input: Exact expected session/project/directory and SQLite connection.
    /// - Output: Void on byte-exact owner match; otherwise throws.
    /// - What: Verify the saved row's ownership without aliases or selection inference.
    /// - Dependencies: SQLite statement, requiredText.
    static func requireOwner(_ owner: OrdinaryStoredHistoryOwner, on connection: Connection) throws {
        let query = try connection.prepare("""
            SELECT CAST(id AS BLOB), CAST(project_id AS BLOB), CAST(directory AS BLOB)
            FROM sessions WHERE id = ? COLLATE BINARY
              AND project_id = ? COLLATE BINARY AND directory = ? COLLATE BINARY
              AND typeof(id) = 'text' AND typeof(project_id) = 'text' AND typeof(directory) = 'text'
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory)
        guard let row = try query.failableNext() else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
        guard row.count == 3,
              try requiredText(row[0]).utf8.elementsEqual(owner.sessionID.utf8),
              try requiredText(row[1]).utf8.elementsEqual(owner.storedProjectID.utf8),
              try requiredText(row[2]).utf8.elementsEqual(owner.storedDirectory.utf8),
              try query.failableNext() == nil else { throw OrdinaryStoredHistoryReadError.invalidRecord }
    }

    /// - Input: Exact saved owner and opened SQLite connection.
    /// - Output: Chronologically ordered records with full ordered parts.
    /// - What: Join full part payloads by exact parent row, never by global call ID.
    /// - Dependencies: messageSQL, partSQL, decodePart.
    static func readEntries(_ owner: OrdinaryStoredHistoryOwner,
                            on connection: Connection) throws -> [OrdinaryStoredHistoryEntry] {
        var entries: [OrdinaryStoredHistoryEntry] = []
        let rows = try connection.prepare(messageSQL, owner.sessionID)
        while let row = try rows.failableNext() {
            entries.append(try message(row, owner: owner))
        }
        // The parts SELECT uses the same parent order as the message SELECT.
        // Advance through parents with no parts without retaining a second map.
        let parts = try connection.prepare(partSQL, owner.sessionID)
        var index = 0
        while let row = try parts.failableNext() {
            let (parent, part) = try decodePart(row)
            while index < entries.count && entries[index].rowID != parent { index += 1 }
            guard index < entries.count,
                  entries[index].record.id.utf8.elementsEqual(part.messageId.utf8) else {
                throw OrdinaryStoredHistoryReadError.invalidRecord
            }
            entries[index].parts.append(part)
        }
        return entries
    }

    // Read text as BLOB to avoid SQLite.swift's C-string truncation on a
    // stored NUL or lossy decoding of malformed UTF-8. Type flags are checked
    // in the decoder, not filtered in WHERE, so invalid payloads fail the read.
    private static let messageSQL = """
        SELECT rowid, created_at, CAST(id AS BLOB), CAST(session_id AS BLOB),
               CAST(role AS BLOB), CAST(content AS BLOB), CAST(reasoning AS BLOB),
               is_finished, CAST(model_id AS BLOB), CAST(provider_id AS BLOB),
               prompt_tokens, completion_tokens, CAST(cost_usd AS REAL), CAST(metadata AS BLOB),
               typeof(id) = 'text' AND typeof(session_id) = 'text'
                 AND typeof(role) = 'text' AND typeof(content) = 'text'
                 AND (reasoning IS NULL OR typeof(reasoning) = 'text')
                 AND (model_id IS NULL OR typeof(model_id) = 'text')
                 AND (provider_id IS NULL OR typeof(provider_id) = 'text')
                 AND (cost_usd IS NULL OR typeof(cost_usd) IN ('integer', 'real'))
                 AND (metadata IS NULL OR typeof(metadata) = 'text')
        FROM messages WHERE session_id = ? COLLATE BINARY
        ORDER BY created_at, rowid
        """

    private static let partSQL = """
        SELECT m.rowid, CAST(p.id AS BLOB), CAST(p.message_id AS BLOB), CAST(p.type AS BLOB),
               CAST(p.content AS BLOB), CAST(p.tool_name AS BLOB), CAST(p.tool_args AS BLOB),
               CAST(p.tool_result AS BLOB), CAST(p.tool_call_id AS BLOB), p.sequence_order,
               typeof(p.id) = 'text' AND typeof(p.message_id) = 'text' AND typeof(p.type) = 'text'
                 AND (p.content IS NULL OR typeof(p.content) = 'text')
                 AND (p.tool_name IS NULL OR typeof(p.tool_name) = 'text')
                 AND (p.tool_args IS NULL OR typeof(p.tool_args) = 'text')
                 AND (p.tool_result IS NULL OR typeof(p.tool_result) = 'text')
                 AND (p.tool_call_id IS NULL OR typeof(p.tool_call_id) = 'text')
        FROM messages AS m CROSS JOIN message_parts AS p ON p.message_id = m.id COLLATE BINARY
        WHERE m.session_id = ? COLLATE BINARY
        ORDER BY m.created_at, m.rowid, p.sequence_order, p.rowid
        """

    /// - Input: One raw SQLite message row and exact owner.
    /// - Output: Validated typed message entry or explicit malformed-row error.
    /// - What: Decode exact text and null values with stable date/rowid ordering.
    /// - Dependencies: MessageRecord, identifier, optionalText.
    private static func message(_ row: [Binding?], owner: OrdinaryStoredHistoryOwner)
        throws -> OrdinaryStoredHistoryEntry {
        guard row.count == 15, row[14] as? Int64 == 1,
              let rowID = row[0] as? Int64, let time = row[1] as? Int64,
              let finished = row[7] as? Int64, finished == 0 || finished == 1,
              row[10] == nil || row[10] is Int64, row[11] == nil || row[11] is Int64,
              row[12] == nil || row[12] is Double else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let id = try identifier(row[2])
        let sessionID = try identifier(row[3])
        guard sessionID.utf8.elementsEqual(owner.sessionID.utf8) else {
            throw OrdinaryStoredHistoryReadError.invalidRecord
        }
        let record = MessageRecord(
            id: id, sessionId: sessionID, role: try requiredText(row[4]), content: try requiredText(row[5]),
            createdAt: Date(timeIntervalSince1970: TimeInterval(time)), reasoning: try optionalText(row[6]),
            isFinished: finished == 1, modelId: try optionalText(row[8]), providerId: try optionalText(row[9]),
            promptTokens: (row[10] as? Int64).map(Int.init), completionTokens: (row[11] as? Int64).map(Int.init),
            costUsd: row[12] as? Double, metadata: try optionalText(row[13]))
        return .init(record: record, createdAtSeconds: time, rowID: rowID)
    }

    /// - Input: One raw joined SQLite part row.
    /// - Output: Exact parent rowid and typed part, or an error.
    /// - What: Preserve nil versus empty tool results and byte-exact identifiers.
    /// - Dependencies: MessagePartRecord, identifier, optionalText.
    private static func decodePart(_ row: [Binding?]) throws -> (Int64, MessagePartRecord) {
        guard row.count == 11, row[10] as? Int64 == 1,
              let parent = row[0] as? Int64, let sequence = row[9] as? Int64 else {
            throw OrdinaryStoredHistoryReadError.invalidRecord
        }
        return (parent, .init(id: try identifier(row[1]), messageId: try identifier(row[2]),
            type: try requiredText(row[3]), content: try optionalText(row[4]), toolName: try optionalText(row[5]),
            toolArgs: try optionalText(row[6]), toolResult: try optionalText(row[7]),
            toolCallId: try optionalText(row[8]), sequenceOrder: Int(sequence)))
    }

    /// - Input: Optional SQLite binding expected to contain nonnull UTF-8 bytes.
    /// - Output: Exact decoded string or invalidRecord.
    /// - What: Reject malformed/non-BLOB data and non-roundtripping UTF-8.
    /// - Dependencies: SQLite.Blob, Foundation UTF-8.
    private static func requiredText(_ value: Binding?) throws -> String {
        guard let raw = value as? Blob, let text = String(bytes: raw.bytes, encoding: .utf8),
              text.utf8.elementsEqual(raw.bytes) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return text
    }

    /// - Input: Optional raw SQLite text binding.
    /// - Output: Nil for SQL NULL or exact nonnull UTF-8.
    /// - What: Distinguish an absent payload from a recorded empty string.
    /// - Dependencies: requiredText.
    private static func optionalText(_ value: Binding?) throws -> String? {
        guard let value else { return nil }
        return try requiredText(value)
    }

    /// - Input: Raw identifier binding from a saved message or part.
    /// - Output: Nonempty, NUL-free exact UTF-8 identifier, or error.
    /// - What: Disallow ambiguous/invalid row identities without normalizing Unicode.
    /// - Dependencies: requiredText.
    private static func identifier(_ value: Binding?) throws -> String {
        let text = try requiredText(value)
        guard !text.isEmpty, !text.utf8.contains(0) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return text
    }
}

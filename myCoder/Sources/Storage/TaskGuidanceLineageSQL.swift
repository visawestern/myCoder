import Foundation
import CryptoKit
import SQLite
import MyCoderCore

enum TaskGuidanceLineageSQL {
    struct Row {
        let rowID: Int64
        let created: Int64
        let id: String
        let role: String
        let body: String
        let finished: Bool
        let metadata: String?
    }

    /// - Input: exact owner and bounded two-to-five-row ceiling.
    /// - Output: newest bounded user/assistant rows of this saved owner.
    /// - What: no full-history scan or ancestor guessing; reject malformed/oversized evidence.
    /// - Dependencies: SQLite exact byte comparisons and ordered message index.
    static func suffix(owner: OrdinaryStoredHistoryOwner, count: Int,
                       connection: Connection) throws -> [Row] {
        let standalone = owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        let projectCurrent = standalone ? true : (try connection.scalar(
            "SELECT 1 FROM projects WHERE id=? COLLATE BINARY AND path=? COLLATE BINARY AND archived_at IS NULL",
            owner.storedProjectID, owner.storedDirectory) as? Int64 == 1)
        guard (2...5).contains(count), projectCurrent,
              try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID,
                  projectRoot: standalone ? ChatSession.standaloneProjectKey : owner.storedDirectory,
                  directory: owner.storedDirectory),
              try connection.scalar("SELECT 1 FROM main.sessions WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY AND directory=? COLLATE BINARY AND is_archived=0 AND parent_session_id IS NULL AND subagent_status IS NULL",
                  owner.sessionID, owner.storedProjectID, owner.storedDirectory) as? Int64 == 1
        else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
        let query = try connection.prepare(rowProjection + " " + """
            FROM main.messages WHERE session_id=? COLLATE BINARY AND role IN ('user','assistant')
            ORDER BY created_at DESC,rowid DESC LIMIT ?
            """, owner.sessionID, Int64(count))
        var result: [Row] = []
        while let row = try query.failableNext() { result.append(try decode(row)) }
        return result
    }

    /// - Input: one exact owner and original physical row ID.
    /// - Output: bounded exact row, never a guessed root or a full-history search.
    /// - What: use the same strict bounded row shape as suffix reads.
    /// - Dependencies: indexed message ID and exact owner.
    static func row(owner: OrdinaryStoredHistoryOwner, id: String, connection: Connection) throws -> Row? {
        let query = try connection.prepare(rowProjection + " " + """
            FROM main.messages WHERE session_id=? COLLATE BINARY AND id=? COLLATE BINARY AND role IN ('user','assistant')
            """, owner.sessionID, id)
        guard let row = try query.failableNext(), try query.failableNext() == nil else { return nil }
        return try decode(row)
    }

    private static let rowProjection = """
            SELECT rowid,created_at,CASE WHEN length(CAST(id AS BLOB))<=4096 THEN CAST(id AS BLOB) END,
              CAST(role AS BLOB),CASE WHEN length(CAST(content AS BLOB))<=2097152 THEN CAST(content AS BLOB) END,
              is_finished,CASE WHEN length(CAST(metadata AS BLOB))<=262144 THEN CAST(metadata AS BLOB) END,metadata IS NULL,
              typeof(id)='text' AND typeof(role)='text' AND typeof(content)='text' AND (metadata IS NULL OR typeof(metadata)='text') AND (role!='user' OR (parent_message_id IS NULL AND edit_of_message_id IS NULL))

            """

    /// - Input: one raw bounded row. Output: exact decoded typed source or refusal.
    /// - What: no lossy text coercion or edited/relinked human provenance.
    /// - Dependencies: strict raw SQLite values.
    private static func decode(_ row: [Binding?]) throws -> Row {
        guard row.count == 9, row[8] as? Int64 == 1, let rowID = row[0] as? Int64, rowID > 0,
              let created = row[1] as? Int64, let id = text(row[2]), let role = text(row[3]), let body = text(row[4]),
              let finished = row[5] as? Int64, finished == 0 || finished == 1,
              let isNull = row[7] as? Int64, isNull == 0 || isNull == 1 else {
            throw OrdinaryStoredHistoryReadError.invalidRecord
        }
        let metadata = text(row[6])
        guard (metadata == nil) == (isNull == 1) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return .init(rowID: rowID, created: created, id: id, role: role, body: body,
                     finished: finished == 1, metadata: metadata)
    }

    /// - Input: completed original plain human pair and current physical attempt.
    /// - Output: bounded metadata-only source admission.
    /// - What: never materialize arbitrary large part/ledger bodies while considering inherited advice.
    /// - Dependencies: same indexed stored pair and ledger rows.
    static func boundedOriginalSources(human: Row, answer: Row, attemptID: UUID, connection: Connection) throws -> Bool {
        let parts = try connection.prepare("""
            SELECT type='text' AND sequence_order=0 AND length(CAST(id AS BLOB))<=4096
              AND length(CAST(content AS BLOB))<=65536 AND tool_name IS NULL AND tool_args IS NULL
              AND tool_result IS NULL AND tool_call_id IS NULL
            FROM main.message_parts WHERE message_id=? COLLATE BINARY ORDER BY sequence_order,rowid LIMIT 2
            """, human.id)
        guard let first = try parts.failableNext(), first.count == 1, first[0] as? Int64 == 1,
              try parts.failableNext() == nil else { return false }
        return try connection.scalar("""
            SELECT CASE WHEN typeof(payload)='blob' AND length(payload) BETWEEN 1 AND 4194304 THEN 1 ELSE 0 END
            FROM main.ordinary_wire_ledger WHERE assistant_id=? COLLATE BINARY AND attempt_id=? COLLATE BINARY AND is_current=1
            """, answer.id, attemptID.uuidString) as? Int64 == 1
    }

    /// - Input: original new human's observed text mirror and current raw row.
    /// - Output: true only for one unchanged, plain physical text part.
    /// - What: copied IDs, attachments or foreign injected parts cannot rebind authored continuation.
    /// - Dependencies: exact UTF-8 part data and ordered source rows.
    static func matchesPlainPart(_ expected: MessagePartRecord, row: Row, connection: Connection) throws -> Bool {
        let query = try connection.prepare("""
            SELECT CASE WHEN length(CAST(id AS BLOB))<=4096 THEN CAST(id AS BLOB) END,
              CAST(type AS BLOB),CASE WHEN length(CAST(content AS BLOB))<=65536 THEN CAST(content AS BLOB) END,sequence_order,
              tool_name IS NULL AND tool_args IS NULL AND tool_result IS NULL AND tool_call_id IS NULL
            FROM main.message_parts WHERE message_id=? COLLATE BINARY ORDER BY sequence_order,rowid LIMIT 2
            """, row.id)
        guard let part = try query.failableNext(), part.count == 5,
              text(part[0]).map({ Data($0.utf8) }) == Data(expected.id.utf8),
              text(part[1]) == "text", text(part[2]).map({ Data($0.utf8) }) == Data(row.body.utf8),
              part[3] as? Int64 == 0, part[4] as? Int64 == 1,
              try query.failableNext() == nil else { return false }
        return true
    }

    /// - Input: decoded current exact ledger and its transaction.
    /// - Output: digest of the actual persisted payload bytes, not reconstructed JSON.
    /// - What: detect semantically equivalent but byte-different later data.
    /// - Dependencies: indexed ledger lookup and SHA256.
    static func payloadHash(_ ledger: OrdinaryRecordedWireLedger, connection: Connection) throws -> Data {
        guard let bytes = try connection.scalar("""
            SELECT payload FROM main.ordinary_wire_ledger
            WHERE assistant_id=? COLLATE BINARY AND attempt_id=? COLLATE BINARY AND is_current=1
            """, ledger.turn.owner.assistantID, ledger.turn.owner.attemptID.uuidString) as? Blob
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return Data(SHA256.hash(data: Data(bytes.bytes)))
    }

    /// - Input: exact completed receipt, original user row and current owner/transaction.
    /// - Output: no value after metadata CAS or explicit refusal.
    /// - What: append only the known typed field; preserve all unknown metadata and forbid conflicting overwrite.
    /// - Dependencies: JSONEncoder, SQLite json_set and typed metadata round trip.
    static func write(_ record: TaskGuidanceLineageRecord, original: Row, owner: OrdinaryStoredHistoryOwner,
                      connection: Connection) throws {
        guard let raw = original.metadata, let oldInfo = MessageMetadataCodec.decode(raw).sendInfo else {
            throw OrdinaryStoredHistoryReadError.invalidRecord
        }
        if let already = oldInfo.taskGuidanceLineage {
            guard already == record else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return
        }
        guard let rawObject = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let send = rawObject["sendInfo"] as? [String: Any], send["taskGuidanceLineage"] == nil
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = String(decoding: try encoder.encode(record), as: UTF8.self)
        try connection.run("""
            UPDATE main.messages SET metadata=json_set(metadata,'$.sendInfo.taskGuidanceLineage',json(?))
            WHERE rowid=? AND created_at=? AND id=? COLLATE BINARY AND session_id=? COLLATE BINARY
              AND role='user' AND metadata=? COLLATE BINARY
              AND json_valid(metadata) AND json_type(metadata,'$.sendInfo')='object'
              AND json_type(metadata,'$.sendInfo.taskGuidanceLineage') IS NULL
            """, encoded, original.rowID, original.created, original.id, owner.sessionID, raw)
        guard connection.changes == 1,
              let updated = try connection.scalar("SELECT metadata FROM main.messages WHERE rowid=?", original.rowID) as? String
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let previous = MessageMetadataCodec.decode(raw)
        let next = MessageMetadataCodec.decode(updated)
        var expectedInfo = oldInfo
        expectedInfo.taskGuidanceLineage = record
        guard next.sendInfo == expectedInfo, next.contextSummary == previous.contextSummary,
              next.wasInterrupted == previous.wasInterrupted,
              next.recordedLocalPreparationAttempts == previous.recordedLocalPreparationAttempts,
              next.directWaitingProviderText == previous.directWaitingProviderText
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
    }

    /// - Input: actual bounded SQLite blob. Output: exact valid UTF-8 or nil.
    /// - What: fail closed on damaged/oversized text.
    /// - Dependencies: SQLite.Blob and UTF-8.
    private static func text(_ value: Binding?) -> String? {
        guard let blob = value as? Blob, let result = String(bytes: blob.bytes, encoding: .utf8),
              result.utf8.elementsEqual(blob.bytes) else { return nil }
        return result
    }
}

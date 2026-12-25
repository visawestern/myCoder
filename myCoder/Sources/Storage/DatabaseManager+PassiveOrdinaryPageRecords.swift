import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: exact owner and the bounded ordered predecessor IDs from an issued receipt.
    /// - Output: typed PK-IN message projection, without OFFSET or a session-index ordering scan.
    /// - What: the owner comparison uses its exact stored UTF-8 bytes and
    ///   deliberately disqualifies the session index; only the indexed id-IN
    ///   predicate can select rows. The caller sorts at most 40 exact positions.
    /// - Dependencies: SQLite primary key, parameterized expressions, canonical decoder columns.
    func passiveOrdinaryPageQuery(sessionID: String, predecessorIDs: [String]) -> Table? {
        guard PassiveVisualHistorySQL.isIdentifier(sessionID), (1...40).contains(predecessorIDs.count),
              predecessorIDs.allSatisfy(PassiveVisualHistorySQL.isIdentifier),
              Set(predecessorIDs).count == predecessorIDs.count else { return nil }
        let owner = SQLite.Expression<Bool>(
            "typeof(session_id) = 'text' AND CAST(session_id AS BLOB) = ?",
            [Blob(bytes: Array(sessionID.utf8))])
        // Row.get for an optional field returns nil for a mismatched SQLite
        // datatype, so exclude malformed types before the shared decoder.
        let types = SQLite.Expression<Bool>(literal: """
            typeof(id) = 'text' AND typeof(role) = 'text' AND typeof(content) = 'text'
            AND typeof(created_at) = 'integer' AND typeof(is_finished) = 'integer'
            AND is_finished IN (0, 1)
            AND (reasoning IS NULL OR typeof(reasoning) = 'text')
            AND (model_id IS NULL OR typeof(model_id) = 'text')
            AND (provider_id IS NULL OR typeof(provider_id) = 'text')
            AND (prompt_tokens IS NULL OR typeof(prompt_tokens) = 'integer')
            AND (completion_tokens IS NULL OR typeof(completion_tokens) = 'integer')
            AND (cost_usd IS NULL OR typeof(cost_usd) = 'real')
            AND (metadata IS NULL OR typeof(metadata) = 'text')
            """)
        return messages.filter(predecessorIDs.contains(messageId) && owner && types)
            .select(messageRowID, messageId, messageSessionId, messageRole, messageContent,
                    messageCreatedAt, messageReasoning, messageIsFinished, messageModelId,
                    messageProviderId, messagePromptTokens, messageCompletionTokens, messageCostUsd,
                    messageMetadata)
    }

    /// - Input: the existing exact read snapshot, actual interval and its issued predecessor receipt.
    /// - Output: the same full message records as the ordinary page, in exact persisted order or nil.
    /// - What: reprove owner/project/directory before reading any body. Only
    ///   the bounded issued IDs may cross the local record decoder, not the
    ///   earlier history. Malformed typed values are denied before its subscripts.
    /// - Dependencies: withPassiveVisualSnapshot, exact owner and shared canonical decoder.
    func readPassiveOrdinaryPageRecords(
        connection: Connection, interval: PassiveVisualHistoryInterval,
        receipt: PassiveVisualHistoryOrdinaryNavigationReceipt
    ) throws -> [MessageRecord]? {
        guard receipt.exact.intervalID == interval.intervalID,
              receipt.residentWindowStart >= receipt.rowCount,
              try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory),
              let query = passiveOrdinaryPageQuery(sessionID: interval.sessionID,
                                                    predecessorIDs: receipt.predecessorIDs) else { return nil }
        let rows = try SQLiteSafeQuery.rows(connection.prepareRowIterator(query))
        guard rows.count == receipt.rowCount else { return nil }
        var checked = rows.compactMap { row in
            try? checkedPassiveOrdinaryRecord(row) // best-effort: malformed persisted typed fields deny this strict page without forcing the legacy decoder
        }
        guard checked.count == rows.count else { return nil }
        checked.sort {
            $0.position.createdAt == $1.position.createdAt
                ? $0.position.rowID < $1.position.rowID : $0.position.createdAt < $1.position.createdAt
        }
        guard let first = checked.first?.position,
              PassiveVisualHistorySQL.exactPosition(first, receipt.continuationFirst),
              zip(checked, receipt.exact.prefix).allSatisfy({ row, key in
                  row.record.sessionId.utf8.elementsEqual(interval.sessionID.utf8)
                    && row.record.id.utf8.elementsEqual(key.id.utf8)
                    && row.record.role.utf8.elementsEqual(key.role.utf8)
              }) else { return nil }
        return checked.map(\.record)
    }

    /// - Input: one typed SQLite row from the issued-ID projection.
    /// - Output: actual integer order position and unchanged existing MessageRecord.
    /// - What: the query excludes malformed required/optional storage types;
    ///   throwing typed gets guard the decoder's subscripts without a
    ///   separate body interpretation.
    /// - Dependencies: SQLite Row.get, existing decodeMessageRow.
    private func checkedPassiveOrdinaryRecord(_ row: Row)
        throws -> (position: LocalDisplayHistoryPosition, record: MessageRecord) {
        let id = try row.get(messageId)
        let createdAt = try row.get(messageCreatedAt)
        let rowID = try row.get(messageRowID)
        _ = try row.get(messageSessionId)
        _ = try row.get(messageRole)
        _ = try row.get(messageContent)
        _ = try row.get(messageReasoning)
        _ = try row.get(messageIsFinished)
        _ = try row.get(messageModelId)
        _ = try row.get(messageProviderId)
        _ = try row.get(messagePromptTokens)
        _ = try row.get(messageCompletionTokens)
        _ = try row.get(messageCostUsd)
        _ = try row.get(messageMetadata)
        return (.init(id: id, createdAt: createdAt, rowID: rowID), decodeMessageRow(row))
    }
}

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
    func passiveOrdinaryPageQuery(sessionID: String, predecessorIDs: [String], strictInlineText: Bool = false) -> Table? {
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
        let content: any Expressible = strictInlineText ? inlineOrdinaryContentBytes : messageContent
        return messages.filter(predecessorIDs.contains(messageId) && owner && types)
            .select(messageRowID, messageId, messageSessionId, messageRole, content,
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
              let checked = try orderedOrdinaryRecords(connection, interval: interval, ids: receipt.predecessorIDs),
              let first = checked.first?.position,
              PassiveVisualHistorySQL.exactPosition(first, receipt.continuationFirst),
              zip(checked, receipt.exact.prefix).allSatisfy({ row, key in
                  row.record.id.utf8.elementsEqual(key.id.utf8)
                    && row.record.role.utf8.elementsEqual(key.role.utf8)
              }) else { return nil }
        return checked.map(\.record)
    }

    /// - Input: Receipts issued by a single adjacent page, in display order.
    /// - Output: Only records for the identical database rows.
    /// - What: Resolve a requested page to the same data used by ordinary message controls.
    /// - Dependencies: Ordered tuple identity and the caller's original SQLite snapshot.
    func inlineRecords(_ connection: Connection, interval: PassiveVisualHistoryInterval,
                       receipts: [PassiveVisualHistoryRowReceipt]) throws -> [MessageRecord]? {
        guard receipts.allSatisfy({ $0.intervalID == interval.intervalID }),
              let checked = try orderedOrdinaryRecords(connection, interval: interval,
                  ids: receipts.map { $0.position.id }, strictInlineText: true),
              zip(checked, receipts).allSatisfy({
                  PassiveVisualHistorySQL.exactPosition($0.position, $1.position)
              }) else { return nil }
        return checked.map(\.record)
    }

    /// - Input: At most forty exact keys from the caller's interval.
    /// - Output: Typed rows sorted by creation time and SQLite row number.
    /// - What: Share strict decoding between ordinary navigation and local display.
    /// - Dependencies: SQLiteSafeQuery and the session owner check.
    private func orderedOrdinaryRecords(_ connection: Connection, interval: PassiveVisualHistoryInterval,
                                        ids: [String], strictInlineText: Bool = false)
        throws -> [(position: LocalDisplayHistoryPosition, record: MessageRecord)]? {
        guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory),
              let query = passiveOrdinaryPageQuery(sessionID: interval.sessionID,
                predecessorIDs: ids, strictInlineText: strictInlineText) else { return nil }
        let rows = try SQLiteSafeQuery.rows(connection.prepareRowIterator(query))
        guard rows.count == ids.count else { return nil }
        var checked = rows.compactMap { row in
            try? checkedPassiveOrdinaryRecord(row, strictInlineText: strictInlineText) // best-effort: malformed persisted typed fields deny this strict page without forcing the legacy decoder
        }
        guard checked.count == rows.count else { return nil }
        checked.sort {
            $0.position.createdAt == $1.position.createdAt
                ? $0.position.rowID < $1.position.rowID : $0.position.createdAt < $1.position.createdAt
        }
        guard checked.allSatisfy({ $0.record.sessionId.utf8.elementsEqual(interval.sessionID.utf8) }) else { return nil }
        return checked
    }

    /// - Input: one typed SQLite row from the issued-ID projection.
    /// - Output: actual integer order position and unchanged existing MessageRecord.
    /// - What: the query excludes malformed required/optional storage types;
    ///   throwing typed gets guard the decoder's subscripts without a
    ///   separate body interpretation.
    /// - Dependencies: SQLite Row.get, existing decodeMessageRow.
    private func checkedPassiveOrdinaryRecord(_ row: Row, strictInlineText: Bool)
        throws -> (position: LocalDisplayHistoryPosition, record: MessageRecord)? {
        let id = try row.get(messageId)
        let createdAt = try row.get(messageCreatedAt)
        let rowID = try row.get(messageRowID)
        let sessionID = try row.get(messageSessionId)
        let role = try row.get(messageRole)
        let content: String
        if strictInlineText {
            // The ordinary inline page uses one payload read. Do not pass
            // malformed UTF-8 or embedded NUL through the SQLite text getter.
            guard let text = PassiveVisualHistorySQL.strictText(try row.get(inlineOrdinaryContentBytes)) else { return nil }
            content = text
        } else {
            content = try row.get(messageContent)
        }
        let record = try MessageRecord(id: id, sessionId: sessionID, role: role, content: content,
            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
            reasoning: row.get(messageReasoning), isFinished: row.get(messageIsFinished),
            modelId: row.get(messageModelId), providerId: row.get(messageProviderId),
            promptTokens: row.get(messagePromptTokens).map { Int($0) },
            completionTokens: row.get(messageCompletionTokens).map { Int($0) },
            costUsd: row.get(messageCostUsd), metadata: row.get(messageMetadata))
        return (.init(id: id, createdAt: createdAt, rowID: rowID), record)
    }

    private var inlineOrdinaryContentBytes: SQLite.Expression<Blob> {
        SQLite.Expression<Blob>(literal: "CAST(content AS BLOB)")
    }
}

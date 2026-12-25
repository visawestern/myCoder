import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: exact current session, 60 resident rows and prepared connection generation.
    /// - Output: exact bounded latest message-table span or nil for unknown/oversize/unanchored data.
    /// - What: select only newest 61 keys to prove older existence; return only newest 60
    ///   payloads after aggregate byte and strict storage type validation in one read snapshot.
    ///   No parts, history writes, active read replacement or old paging changes.
    /// - Dependencies: preparedReceipt, SQLiteSafeQuery and persisted row order.
    package func readBoundedLocalDisplayTail(
        sessionID: String, expectedGeneration: DatabaseStartupReadReceipt
    ) throws -> LocalDisplayHistorySpan? {
        guard !sessionID.isEmpty, sessionID.utf8.count <= 1024, !sessionID.utf8.contains(0),
              let connection = db, preparedReceipt(for: connection) == expectedGeneration else { return nil }
        var raw: [[Binding?]] = []
        try connection.transaction(.deferred) {
            let statement = try connection.prepare(Self.boundedLocalDisplayTailSQL,
                [sessionID, Int64(524_288)])
            raw = try SQLiteSafeQuery.rows(statement)
        }
        guard preparedReceipt(for: connection) == expectedGeneration else { return nil }
        return Self.decodeBoundedLocalDisplayTail(raw, sessionID: sessionID)
    }

    // The sentinel has no payload. The budget is evaluated over at most 60
    // selected rows; large/malformed payloads never cross the Swift boundary.
    // CROSS JOIN fixes loop order: bounded tail keys then rowid point lookups.
    private static let boundedLocalDisplayTailSQL = """
        WITH newest AS MATERIALIZED (
            SELECT rowid AS key, created_at FROM messages
            WHERE session_id = ? COLLATE BINARY
            ORDER BY created_at DESC, rowid DESC LIMIT 61
        ), tail AS MATERIALIZED (
            SELECT key FROM newest ORDER BY created_at DESC, key DESC LIMIT 60
        ), bounds AS (
            SELECT COUNT(*) AS key_count,
                   SUM(typeof(created_at) = 'integer') AS valid_keys FROM newest
        ), verified AS (
            SELECT COUNT(*) AS row_count,
               SUM(length(CAST(m.id AS BLOB)) + length(CAST(m.session_id AS BLOB))
                 + length(CAST(m.role AS BLOB)) + length(CAST(m.content AS BLOB))
                 + COALESCE(length(CAST(m.reasoning AS BLOB)),0)
                 + COALESCE(length(CAST(m.model_id AS BLOB)),0)
                 + COALESCE(length(CAST(m.provider_id AS BLOB)),0)
                 + COALESCE(length(CAST(m.metadata AS BLOB)),0)) AS byte_count
            FROM tail CROSS JOIN messages AS m ON m.rowid = tail.key
            WHERE typeof(m.id) = 'text' AND typeof(m.session_id) = 'text'
              AND typeof(m.role) = 'text' AND typeof(m.content) = 'text'
              AND typeof(m.created_at) = 'integer' AND typeof(m.is_finished) = 'integer'
              AND (m.reasoning IS NULL OR typeof(m.reasoning) = 'text')
              AND (m.model_id IS NULL OR typeof(m.model_id) = 'text')
              AND (m.provider_id IS NULL OR typeof(m.provider_id) = 'text')
              AND (m.metadata IS NULL OR typeof(m.metadata) = 'text')
              AND (m.prompt_tokens IS NULL OR typeof(m.prompt_tokens) = 'integer')
              AND (m.completion_tokens IS NULL OR typeof(m.completion_tokens) = 'integer')
              AND (m.cost_usd IS NULL OR typeof(m.cost_usd) IN ('integer','real'))
        )
        SELECT bounds.key_count, CAST(m.id AS BLOB), CAST(m.session_id AS BLOB),
            CAST(m.role AS BLOB), CAST(m.content AS BLOB), m.created_at, m.rowid,
            CAST(m.reasoning AS BLOB), m.is_finished, CAST(m.model_id AS BLOB),
            CAST(m.provider_id AS BLOB), m.prompt_tokens, m.completion_tokens,
            CAST(m.cost_usd AS REAL), CAST(m.metadata AS BLOB)
        FROM tail CROSS JOIN messages AS m ON m.rowid = tail.key
        CROSS JOIN bounds CROSS JOIN verified
        WHERE bounds.key_count = 61 AND bounds.valid_keys = 61
          AND verified.row_count = 60 AND verified.byte_count <= ?
        ORDER BY m.created_at, m.rowid
        """

    /// - Input: bounded SQL rows and current exact session spelling.
    /// - Output: anchored latest span, never a synthetic empty or partial proof.
    /// - What: strict UTF-8, ordered distinct identities and real preceding row existence.
    /// - Dependencies: LocalDisplayHistorySpan and decodeBoundedLocalDisplayRow.
    private static func decodeBoundedLocalDisplayTail(
        _ raw: [[Binding?]], sessionID: String
    ) -> LocalDisplayHistorySpan? {
        guard raw.count == 60 else { return nil }
        let rows = raw.compactMap { decodeBoundedLocalDisplayRow($0, sessionID: sessionID) }
        guard rows.count == raw.count, let first = rows.first, first.role == "user",
              let last = rows.last, Set(rows.map(\.position.id)).count == rows.count,
              zip(rows, rows.dropFirst()).allSatisfy({ a, b in
                a.position.createdAt < b.position.createdAt
                    || (a.position.createdAt == b.position.createdAt && a.position.rowID < b.position.rowID)
              }) else { return nil }
        return .init(sessionID: sessionID, rows: rows, upper: last.position,
                     upperIsExclusive: false, earlierCursor: first.position)
    }

    /// - Input: one bounded row, only BLOB access for text.
    /// - Output: exact message-table row or nil, never lossy replacement.
    /// - What: accept explicit NULL optional fields but refuse malformed bytes/types.
    /// - Dependencies: strictBoundedText and LocalDisplayHistorySpanRow.
    private static func decodeBoundedLocalDisplayRow(
        _ row: [Binding?], sessionID: String
    ) -> LocalDisplayHistorySpanRow? {
        guard row.count == 15, row[0] as? Int64 == 61,
              let id = strictBoundedText(row[1]), !id.isEmpty, id.utf8.count <= 1024,
              let owner = strictBoundedText(row[2]), owner.utf8.elementsEqual(sessionID.utf8),
              let role = strictBoundedText(row[3]), ["user", "assistant", "system"].contains(role),
              let content = strictBoundedText(row[4]), let time = row[5] as? Int64,
              let rowID = row[6] as? Int64, let finished = row[8] as? Int64, [0, 1].contains(finished),
              [7, 9, 10, 14].allSatisfy({ row[$0] == nil || strictBoundedText(row[$0]) != nil }),
              [11, 12].allSatisfy({ row[$0] == nil || row[$0] is Int64 }),
              row[13] == nil || row[13] is Double else { return nil }
        return .init(position: .init(id: id, createdAt: time, rowID: rowID), sessionID: owner,
            role: role, content: content, reasoning: strictBoundedText(row[7]),
            persistedIsFinished: finished == 1, modelID: strictBoundedText(row[9]),
            providerID: strictBoundedText(row[10]), promptTokens: row[11] as? Int64,
            completionTokens: row[12] as? Int64, costUSD: row[13] as? Double,
            metadata: strictBoundedText(row[14]))
    }

    /// - Input: bounded SQLite BLOB text value.
    /// - Output: strict original UTF-8 or nil.
    /// - What: refuse replacement characters from malformed TEXT and NUL truncation.
    /// - Dependencies: Blob and String byte initializer.
    private static func strictBoundedText(_ cell: Binding?) -> String? {
        guard let blob = cell as? Blob, !blob.bytes.contains(0),
              let value = String(bytes: blob.bytes, encoding: .utf8),
              value.utf8.elementsEqual(blob.bytes) else { return nil }
        return value
    }
}

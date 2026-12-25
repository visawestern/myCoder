import Foundation
import SQLite

/// One message-table row read for passive display. The persisted finished flag
/// is returned as data, never interpreted as a successful/complete turn.
/// Parts (including tool-result bodies) are intentionally not loaded here.
package struct LocalDisplayHistorySpanRow: Equatable, Sendable {
    package let position: LocalDisplayHistoryPosition
    package let sessionID: String
    package let role: String
    package let content: String
    package let reasoning: String?
    package let persistedIsFinished: Bool
    package let modelID: String?
    package let providerID: String?
    package let promptTokens: Int64?
    package let completionTokens: Int64?
    package let costUSD: Double?
    package let metadata: String?

    /// Conversion to the existing message-table payload, with no new
    /// operational interpretation or message-store mutation.
    package var record: MessageRecord {
        MessageRecord(id: position.id, sessionId: sessionID, role: role, content: content,
                      createdAt: Date(timeIntervalSince1970: TimeInterval(position.createdAt)),
                      reasoning: reasoning, isFinished: persistedIsFinished,
                      modelId: modelID, providerId: providerID,
                      promptTokens: promptTokens.map { Int($0) },
                      completionTokens: completionTokens.map { Int($0) },
                      costUsd: costUSD, metadata: metadata)
    }
}

/// An atomic read-only span in the existing history order. These are USER
/// anchors, not proven complete turns. The caller must preserve unknown turns
/// and independently prove ownership/continuity before using this in a view.
package struct LocalDisplayHistorySpan: Equatable, Sendable {
    package let sessionID: String
    package let rows: [LocalDisplayHistorySpanRow]
    package let upper: LocalDisplayHistoryPosition?
    package let upperIsExclusive: Bool
    /// If present, use this exact first user key for the preceding page.
    package let earlierCursor: LocalDisplayHistoryPosition?
    package var hasEarlierRows: Bool { earlierCursor != nil }
    package var hasNewerRows: Bool { upperIsExclusive }
    package var userAnchors: [LocalDisplayHistoryPosition] {
        rows.filter { $0.role == "user" }.map(\.position)
    }
}

extension DatabaseManager {
    /// - Input: one session, optional exact owned user-row cursor, positive user-anchor limit.
    /// - Output: contiguous message-table span and stable earlier cursor; nil for invalid cursor/limit.
    /// - What: boundaries and row payloads come from one SQLite SELECT snapshot.
    ///   The standalone deferred transaction serializes this connection through the read.
    ///   No OFFSET over message rows, no writes, no parts hydration, no completion inference.
    ///   If fewer anchors remain, include the unanchored prefix rather than dropping it.
    /// - Dependencies: installed message table order and SQLiteSafeQuery.
    package func readLocalDisplayHistorySpan(
        sessionID: String, before: LocalDisplayHistoryPosition? = nil, userAnchorCount: Int
    ) throws -> LocalDisplayHistorySpan? {
        guard let db else { throw DatabaseError.notInitialized }
        guard userAnchorCount > 0, userAnchorCount < Int.max else { return nil }

        // These two predicate strings are fixed SQL chosen by cursor presence.
        // Every actual identity, coordinate and count is passed as a binding.
        let upperQuery: String
        var bindings: [Binding?] = [sessionID]
        if let before {
            upperQuery = """
                SELECT id, created_at, rowid AS ordered_rowid FROM messages
                WHERE session_id = ? AND role = 'user' AND id = ? AND created_at = ? AND rowid = ?
                """
            bindings += [before.id, before.createdAt, before.rowID]
        } else {
            upperQuery = """
                SELECT id, created_at, rowid AS ordered_rowid FROM messages
                WHERE session_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 1
                """
        }
        let comparator = before == nil ? "<=" : "<"
        bindings += [sessionID, userAnchorCount + 1, userAnchorCount, userAnchorCount - 1, sessionID, sessionID]
        var raw: [[Binding?]] = []
        // SQLite.swift serializes the entire deferred transaction on its
        // connection queue. This also fences same-connection writers during
        // row stepping, not just writes on other SQLite connections.
        try db.transaction(.deferred) {
            let statement = try db.prepare(Self.localDisplaySpanSQL(upperQuery: upperQuery, comparator: comparator),
                                           bindings)
            raw = try SQLiteSafeQuery.rows(statement)
        }
        return try Self.decodeLocalDisplaySpan(raw, sessionID: sessionID, before: before)
    }

    /// - Input: fixed upper-selection SQL and inclusive/exclusive comparison.
    /// - Output: one SELECT resolving all boundaries and payloads in the same read transaction.
    /// - What: bound the candidate index scan, choose the lower key, and fetch the
    ///   owned interval. A left join preserves the valid empty-before-first receipt.
    /// - Dependencies: SQLite CTEs and lexicographic timestamp/rowid tuples.
    private static func localDisplaySpanSQL(upperQuery: String, comparator: String) -> String {
        """
        WITH upper_boundary AS (
            \(upperQuery)
        ), candidate_anchors AS (
            SELECT m.created_at, m.rowid AS ordered_rowid
            FROM messages AS m
            WHERE m.session_id = ? AND m.role = 'user'
              AND (m.created_at, m.rowid) \(comparator) (SELECT created_at, ordered_rowid FROM upper_boundary)
            ORDER BY m.created_at DESC, m.rowid DESC LIMIT ?
        ), earlier AS (
            SELECT COUNT(*) > ? AS present FROM candidate_anchors
        ), selected_lower AS (
            SELECT created_at, ordered_rowid FROM candidate_anchors
            ORDER BY created_at DESC, ordered_rowid DESC LIMIT 1 OFFSET ?
        ), first_row AS (
            SELECT created_at, rowid AS ordered_rowid FROM messages
            WHERE session_id = ? ORDER BY created_at, rowid LIMIT 1
        ), bounds AS (
            SELECT u.id AS upper_id, u.created_at AS upper_time, u.ordered_rowid AS upper_rowid,
                   e.present AS has_earlier,
                   CASE WHEN e.present THEN l.created_at ELSE f.created_at END AS lower_time,
                   CASE WHEN e.present THEN l.ordered_rowid ELSE f.ordered_rowid END AS lower_rowid
            FROM upper_boundary AS u CROSS JOIN earlier AS e
            LEFT JOIN selected_lower AS l ON 1 = 1 LEFT JOIN first_row AS f ON 1 = 1
        )
        SELECT b.upper_id, b.upper_time, b.upper_rowid, b.has_earlier,
               m.id, m.session_id, m.role, m.content, m.created_at, m.rowid, m.reasoning,
               m.is_finished, m.model_id, m.provider_id, m.prompt_tokens, m.completion_tokens,
               CAST(m.cost_usd AS REAL), m.metadata
        FROM bounds AS b LEFT JOIN messages AS m ON m.session_id = ?
            AND (m.created_at, m.rowid) >= (b.lower_time, b.lower_rowid)
            AND (m.created_at, m.rowid) \(comparator) (b.upper_time, b.upper_rowid)
        ORDER BY m.created_at, m.rowid
        """
    }

    /// - Input: raw rows of the single span statement.
    /// - Output: validated immutable payload; distinguish valid empty and invalid cursor.
    /// - What: never silently drop malformed rows or give a foreign row an owned receipt.
    /// - Dependencies: stable LocalDisplayHistoryPosition and DatabaseError.
    private static func decodeLocalDisplaySpan(
        _ raw: [[Binding?]], sessionID: String, before: LocalDisplayHistoryPosition?
    ) throws -> LocalDisplayHistorySpan? {
        guard let first = raw.first else {
            return before == nil
                ? LocalDisplayHistorySpan(sessionID: sessionID, rows: [], upper: nil,
                                          upperIsExclusive: false, earlierCursor: nil)
                : nil
        }
        guard first.count == 18, let upperID = first[0] as? String,
              let upperTime = first[1] as? Int64, let upperRowID = first[2] as? Int64,
              let hasEarlier = first[3] as? Int64, hasEarlier == 0 || hasEarlier == 1 else {
            throw DatabaseError.invalidData
        }
        let upper = LocalDisplayHistoryPosition(id: upperID, createdAt: upperTime, rowID: upperRowID)
        if let before, before != upper { throw DatabaseError.invalidData }
        let rows = try raw.compactMap { row -> LocalDisplayHistorySpanRow? in
            guard row.count == 18, row[0] as? String == upperID, row[1] as? Int64 == upperTime,
                  row[2] as? Int64 == upperRowID, row[3] as? Int64 == hasEarlier else {
                throw DatabaseError.invalidData
            }
            if row[4] == nil, raw.count == 1, hasEarlier == 0, before != nil { return nil }
            return try decodeLocalDisplayRow(row, sessionID: sessionID)
        }
        if before == nil, rows.last?.position != upper { throw DatabaseError.invalidData }
        let earlierCursor: LocalDisplayHistoryPosition?
        if hasEarlier == 1 {
            guard let firstRow = rows.first, firstRow.role == "user" else { throw DatabaseError.invalidData }
            earlierCursor = firstRow.position
        } else {
            earlierCursor = nil
        }
        return LocalDisplayHistorySpan(sessionID: sessionID, rows: rows, upper: upper,
                                       upperIsExclusive: before != nil, earlierCursor: earlierCursor)
    }

    /// - Input: one row from the owned SELECT interval.
    /// - Output: typed message-table payload, without extra part/history reads.
    /// - What: preserve original ids, text, metadata and persisted flag exactly.
    /// - Dependencies: SQLite binding types.
    private static func decodeLocalDisplayRow(
        _ row: [Binding?], sessionID: String
    ) throws -> LocalDisplayHistorySpanRow {
        guard let id = row[4] as? String, row[5] as? String == sessionID,
              let role = row[6] as? String, let content = row[7] as? String,
              let time = row[8] as? Int64, let rowID = row[9] as? Int64,
              let finished = row[11] as? Int64, finished == 0 || finished == 1 else {
            throw DatabaseError.invalidData
        }
        return LocalDisplayHistorySpanRow(
            position: .init(id: id, createdAt: time, rowID: rowID), sessionID: sessionID,
            role: role, content: content, reasoning: row[10] as? String, persistedIsFinished: finished == 1,
            modelID: row[12] as? String, providerID: row[13] as? String, promptTokens: row[14] as? Int64,
            completionTokens: row[15] as? Int64, costUSD: row[16] as? Double, metadata: row[17] as? String)
    }
}

import SQLite
import MyCoderCore

/// A persisted transcript position in the same total order as local history.
/// This value identifies a row, not a payload or a model-context message.
package struct LocalDisplayHistoryPosition: Equatable, Sendable {
    package let id: String
    package let createdAt: Int64
    package let rowID: Int64
}

/// A read-only receipt of user-row boundaries. The display layer must still
/// decide how to present leading unanchored rows and unfinished turns.
package struct LocalDisplayTurnBoundaries: Equatable, Sendable {
    /// Oldest to newest, including empty-text user rows.
    package let userAnchors: [LocalDisplayHistoryPosition]
    /// The immediate earlier user anchor, if there was one.
    package let precedingUser: LocalDisplayHistoryPosition?
    /// Captured latest row (inclusive), or validated requested cursor
    /// (exclusive). Nil for an empty chat with no supplied cursor.
    package let upper: LocalDisplayHistoryPosition?
    package let upperIsExclusive: Bool
}

extension DatabaseManager {
    /// - Input: session ID, optional owned earlier-page upper user ID, positive turn count.
    /// - Output: metadata receipt; nil for an invalid cursor or invalid count.
    /// - What: reads at most one more user anchor than requested, without
    ///   message/part payloads. Older pages use a stable key, not a row count
    ///   shifted by messages appended at the tail. The upper key and anchor
    ///   candidates come from one SQLite statement.
    /// - Dependencies: SQLiteSafeQuery, messages' (created_at, rowid) order.
    package func readLocalDisplayTurnBoundaries(
        sessionID: String, beforeUserID: String? = nil, count: Int
    ) throws -> LocalDisplayTurnBoundaries? {
        guard let db else { throw DatabaseError.notInitialized }
        guard count > 0, count < Int.max else { return nil }
        let statement: Statement
        if let beforeUserID {
            statement = try db.prepare("""
                WITH upper_boundary AS (
                    SELECT id, created_at, rowid AS ordered_rowid
                    FROM messages WHERE session_id = ? AND id = ? AND role = 'user'
                ), anchors AS (
                    SELECT id, created_at, rowid AS ordered_rowid
                    FROM messages WHERE session_id = ? AND role = 'user'
                      AND (created_at, rowid) < (
                          SELECT created_at, ordered_rowid FROM upper_boundary
                      )
                    ORDER BY created_at DESC, rowid DESC LIMIT ?
                )
                SELECT upper_boundary.id, upper_boundary.created_at, upper_boundary.ordered_rowid,
                       anchors.id, anchors.created_at, anchors.ordered_rowid
                FROM upper_boundary LEFT JOIN anchors ON 1 = 1
                ORDER BY anchors.created_at DESC, anchors.ordered_rowid DESC
                """, [sessionID, beforeUserID, sessionID, count + 1])
        } else {
            statement = try db.prepare("""
                WITH upper_boundary AS (
                    SELECT id, created_at, rowid AS ordered_rowid
                    FROM messages WHERE session_id = ?
                    ORDER BY created_at DESC, rowid DESC LIMIT 1
                ), anchors AS (
                    SELECT id, created_at, rowid AS ordered_rowid
                    FROM messages WHERE session_id = ? AND role = 'user'
                    ORDER BY created_at DESC, rowid DESC LIMIT ?
                )
                SELECT upper_boundary.id, upper_boundary.created_at, upper_boundary.ordered_rowid,
                       anchors.id, anchors.created_at, anchors.ordered_rowid
                FROM upper_boundary LEFT JOIN anchors ON 1 = 1
                ORDER BY anchors.created_at DESC, anchors.ordered_rowid DESC
                """, [sessionID, sessionID, count + 1])
        }
        let rows = try SQLiteSafeQuery.rows(statement)
        // The LEFT JOIN distinguishes a valid cursor at the oldest turn
        // (one row with NULL anchor) from an absent/foreign/non-user cursor
        // (no rows). An empty latest page is valid.
        if beforeUserID != nil, rows.isEmpty { return nil }
        let upper = rows.first.flatMap { Self.displayPosition($0, at: 0) }
        let newestFirst = rows.compactMap { Self.displayPosition($0, at: 3) }
        return LocalDisplayTurnBoundaries(
            userAnchors: Array(newestFirst.prefix(count).reversed()),
            precedingUser: newestFirst.dropFirst(count).first,
            upper: upper,
            upperIsExclusive: beforeUserID != nil
        )
    }

    /// - Input: one SQLite metadata row and the start of its three columns.
    /// - Output: position, or nil for an absent LEFT JOIN anchor.
    /// - What: keeps exact row identity/time without loading message bodies.
    /// - Dependencies: SQLite binding types.
    private static func displayPosition(_ row: [Binding?], at offset: Int) -> LocalDisplayHistoryPosition? {
        guard let id = row[offset] as? String,
              let createdAt = row[offset + 1] as? Int64,
              let rowID = row[offset + 2] as? Int64 else { return nil }
        return LocalDisplayHistoryPosition(id: id, createdAt: createdAt, rowID: rowID)
    }
}

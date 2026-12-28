import Foundation
import MyCoderCore
import SQLite

extension DatabaseManager {
    /// - Input: the verified local visit and the user row initiating this request.
    /// - Output: exact eligible IDs, excluding later rows and all other chats.
    /// - What: apply the owner proof before mining, ranking or inserting memory.
    /// - Dependencies: prepared DB, previous user messages and immutable project keys.
    package func earlierPointMemoryIDs(scope: PassiveRecordedFileJournalScope,
                                       generation: DatabaseStartupReadReceipt,
                                       userID: String) throws -> Set<Data>? {
        guard let db, pointMemoryOwnerProof(scope: scope, expectedGeneration: generation,
            requestUserID: userID) == .requestOwnerMatched else { return nil }
        let query = try db.prepare("""
            SELECT CAST(m.id AS BLOB) FROM messages m
              JOIN messages r ON r.session_id=m.session_id AND r.id=? AND r.role='user'
            WHERE m.session_id=? AND m.role='user' AND typeof(m.id)='text'
              AND length(CAST(m.id AS BLOB)) BETWEEN 1 AND 1024
              AND typeof(m.created_at)='integer' AND typeof(r.created_at)='integer'
              AND (m.created_at < r.created_at OR (m.created_at=r.created_at AND m.rowid<r.rowid))
            ORDER BY m.created_at DESC, m.rowid DESC LIMIT 200
            """, [userID, scope.sessionID])
        let ids = try SQLiteSafeQuery.rows(query).compactMap { row -> Data? in
            guard let value = Self.strictPointTaskText(row[0]), !value.utf8.contains(0) else { return nil }
            return Data(value.utf8)
        }
        guard preparedReceipt(for: db) == generation else { return nil }
        return Set(ids)
    }

    /// - Input: exact current owner, request and DB generation.
    /// - Output: only active human decisions, constraints and attributed checks.
    /// - What: require an earlier saved source and a complete event pair before ranking.
    /// - Dependencies: bounded point log and original user rows, never assistant claims.
    package func pointRequestSources(scope: PointTaskScope, generation: DatabaseStartupReadReceipt,
                                     userID: String) throws -> [PointTaskEvent] {
        guard let db, !userID.isEmpty, !userID.utf8.contains(0),
              preparedReceipt(for: db) == generation else { return [] }
        let query = try db.prepare("""
            SELECT e.payload, CAST(e.event_id AS BLOB), CAST(e.kind AS BLOB), CAST(e.request_id AS BLOB),
                   CAST(e.user_id AS BLOB), CAST(e.assistant_id AS BLOB)
            FROM point_task_log e
              JOIN sessions s ON s.id=e.session_id AND s.project_id=e.project_root AND s.directory=e.project_root
              JOIN messages r ON r.session_id=s.id AND r.id=? AND r.role='user'
              JOIN messages m ON m.session_id=s.id AND m.id=e.user_id AND m.role='user'
              JOIN point_task_log o ON o.session_id=e.session_id AND o.project_root=e.project_root
                    AND o.request_id=e.request_id AND o.user_id=e.user_id AND o.assistant_id=e.assistant_id
                    AND o.kind='request'
            WHERE e.session_id=? AND e.project_root=?
              AND e.kind IN ('constraint','requirement','decision','observed','failed','withdrawn')
              AND typeof(e.payload)='blob' AND length(e.payload)<=16384
              AND (m.created_at<r.created_at OR (m.created_at=r.created_at AND m.rowid<r.rowid))
            ORDER BY e.observed DESC, e.rowid DESC LIMIT 256
            """, [userID, scope.sessionID, scope.projectRoot])
        let events = try SQLiteSafeQuery.rows(query).reversed().compactMap { row -> PointTaskEvent? in
            guard let user = Self.strictPointTaskText(row[4]), let assistant = Self.strictPointTaskText(row[5]),
                  !user.contains("\0"), !assistant.contains("\0") else { return nil }
            return Self.decodePassivePointEvent(Array(row.prefix(4)), userID: user, assistantID: assistant)
        }
        guard preparedReceipt(for: db) == generation else { return [] }
        return PointTaskReview.activeSources(events)
    }
}

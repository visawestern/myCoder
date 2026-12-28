import Foundation
import MyCoderCore
import SQLite

extension DatabaseManager {
    /// - Input: the prepared connection and the caller's original request snapshot.
    /// - Output: current saved user-row and request-event ownership, or false.
    /// - What: an edit or replacement of the same user ID cannot keep the old
    ///   request card alive on ID equality alone.
    /// - Dependencies: exact SQLite keys and the persisted typed snapshot.
    func hasCurrentPointTaskOwner(_ db: Connection, scope: some PointTaskReadingScope,
                                  snapshot: PointRequestSnapshot) throws -> Bool {
        // SQLite.swift binds text through C strings. Do not let a NUL suffix
        // alias an otherwise valid request or message ID.
        guard ![scope.sessionID, scope.projectRoot, snapshot.requestID,
                snapshot.userID, snapshot.assistantID].contains(where: { $0.utf8.contains(0) })
        else { return false }
        let query = try db.prepare("""
            SELECT CAST(m.content AS BLOB), CAST(m.metadata AS BLOB), CAST(e.event_id AS BLOB), e.payload
            FROM messages m
            JOIN sessions s ON s.id COLLATE BINARY = m.session_id COLLATE BINARY
            JOIN point_task_log e ON e.session_id COLLATE BINARY = m.session_id COLLATE BINARY
                AND e.user_id COLLATE BINARY = m.id COLLATE BINARY
            WHERE m.session_id COLLATE BINARY = ? AND m.id COLLATE BINARY = ?
                AND m.role COLLATE BINARY = 'user' AND s.project_id COLLATE BINARY = ?
                AND s.directory COLLATE BINARY = ? AND e.project_root COLLATE BINARY = ?
                AND e.request_id COLLATE BINARY = ? AND e.assistant_id COLLATE BINARY = ?
                AND e.kind COLLATE BINARY = 'request'
                AND typeof(m.content) = 'text' AND typeof(m.metadata) = 'text'
                AND typeof(e.event_id) = 'text' AND typeof(e.payload) = 'blob' LIMIT 2
            """, [scope.sessionID, snapshot.userID, scope.projectRoot, scope.projectRoot,
                   scope.projectRoot, snapshot.requestID, snapshot.assistantID])
        let rows = try SQLiteSafeQuery.rows(query)
        guard rows.count == 1, let row = rows.first, let prompt = Self.strictPointTaskText(row[0]),
              let metadata = Self.strictPointTaskText(row[1]), !metadata.utf8.contains(0),
              let saved = MessageMetadataCodec.decode(metadata).sendInfo?.pointRequest,
              Self.samePointTaskSnapshot(saved, snapshot), saved.requestID.utf8.elementsEqual(snapshot.requestID.utf8),
              saved.assistantID.utf8.elementsEqual(snapshot.assistantID.utf8),
              saved.belongs(to: scope.sessionID, projectRoot: scope.files?.projectRoot ?? "",
                            userID: snapshot.userID, prompt: prompt),
              let eventID = Self.strictPointTaskText(row[2]), !eventID.utf8.contains(0), let payload = row[3] as? Blob,
              payload.bytes.count <= 16_384 else { return false }
        // The old log has no standalone prompt digest. Match its recorded
        // instant and bounded excerpt in addition to the full current snapshot.
        // Never treat the excerpt by itself as an identity or a success proof.
        do {
            let event = try JSONDecoder().decode(PointTaskEvent.self, from: Data(payload.bytes))
            return event.id.uuidString == eventID && event.kind == .request
                && event.requestID.utf8.elementsEqual(saved.requestID.utf8)
                && event.sourceID.utf8.elementsEqual(saved.userID.utf8)
                && event.occurredAt == saved.recordedAt
                && event.detail.utf8.elementsEqual(PointTaskEvent.excerpt(prompt).utf8)
        } catch {
            // A damaged historical event cannot certify the current row.
            return false
        }
    }

    /// - Input: current request plus the same prepared database connection.
    /// - Output: true only for a unique claim to an existing assistant row in this chat.
    /// - What: ambiguous response linkage cannot lend usage or file records to
    ///   two requests. It does not erase either request's own observed notes.
    /// - Dependencies: exact binary request, user, assistant and session keys.
    func hasUnambiguousPointTaskAssistant(_ db: Connection, scope: some PointTaskReadingScope,
                                         snapshot: PointRequestSnapshot) throws -> Bool {
        guard ![scope.sessionID, snapshot.assistantID].contains(where: { $0.utf8.contains(0) }) else { return false }
        let query = try db.prepare("""
            SELECT CASE WHEN typeof(e.project_root) = 'text' THEN CAST(e.project_root AS BLOB) END,
                   CASE WHEN typeof(e.request_id) = 'text' THEN CAST(e.request_id AS BLOB) END,
                   CASE WHEN typeof(e.user_id) = 'text' THEN CAST(e.user_id AS BLOB) END
            FROM point_task_log e
            JOIN messages m ON m.session_id COLLATE BINARY = e.session_id COLLATE BINARY
                AND m.id COLLATE BINARY = e.assistant_id COLLATE BINARY
                AND m.role COLLATE BINARY = 'assistant'
            WHERE e.session_id COLLATE BINARY = ? AND e.assistant_id COLLATE BINARY = ?
                AND e.kind COLLATE BINARY = 'request' LIMIT 2
            """, [scope.sessionID, snapshot.assistantID])
        let rows = try SQLiteSafeQuery.rows(query)
        guard rows.count == 1, let row = rows.first,
              let root = Self.strictPointTaskText(row[0]), let request = Self.strictPointTaskText(row[1]),
              let user = Self.strictPointTaskText(row[2]) else { return false }
        return root.utf8.elementsEqual(scope.projectRoot.utf8)
            && request.utf8.elementsEqual(snapshot.requestID.utf8)
            && user.utf8.elementsEqual(snapshot.userID.utf8)
    }

    /// - Input: both bounded typed receipts from the caller and current row.
    /// - Output: exact persisted value equality, including Unicode bytes.
    /// - What: Swift String equality alone normalizes equivalent display text.
    /// - Dependencies: deterministic sorted-key Codable serialization.
    private static func samePointTaskSnapshot(_ saved: PointRequestSnapshot, _ caller: PointRequestSnapshot) -> Bool {
        guard saved.materials.count <= 96, caller.materials.count <= 96,
              saved.sources.count <= 12, caller.sources.count <= 12,
              (saved.references?.count ?? 0) <= 6, (caller.references?.count ?? 0) <= 6,
              (saved.guides?.count ?? 0) <= 5, (caller.guides?.count ?? 0) <= 5 else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(saved) == encoder.encode(caller)
        } catch {
            return false
        }
    }

    /// - Input: SQL BLOB projection of a column whose storage type is text.
    /// - Output: exact, valid UTF-8 or nil, without C-string truncation.
    /// - What: never silently replace invalid bytes or stop at an embedded NUL.
    /// - Dependencies: SQLite Blob and strict Foundation UTF-8 decoding.
    static func strictPointTaskText(_ value: Binding?) -> String? {
        guard let bytes = (value as? Blob)?.bytes,
              let text = String(bytes: bytes, encoding: .utf8),
              text.utf8.elementsEqual(bytes) else { return nil }
        return text
    }
}

import Foundation
import SQLite
import MyCoderCore

/// SQL-only read helpers. All statements are used within the exact prepared
/// connection transaction captured by DatabaseManager; no write is performed.
enum PassiveVisualHistorySQL {
    struct Metadata {
        let position: LocalDisplayHistoryPosition
        let role: String
        let finished: Bool
        let streaming: Bool
        let fallbackBytes: Int64
        let hasReasoning: Bool
        let hasMetadata: Bool
        let textCount: Int64
        let textBytes: Int64
        let badTextCount: Int64
        let hasOtherParts: Bool
    }

    struct Payload {
        let fallback: String
        var texts: [String] = []
        var textBytes: Int64 = 0
    }

    static let byteBudget: Int64 = 524_288
    static let partBudget: Int64 = 512
    static let positionColumns = """
        CASE WHEN typeof(id) = 'text' AND length(CAST(id AS BLOB)) <= 1024
             THEN CAST(id AS BLOB) END, created_at, rowid
        """

    /// - Input: identifier supplied by the scene.
    /// - Output: true only for a bounded nonempty exact string.
    /// - What: reject unbounded or NUL identifiers before SQLite binding.
    /// - Dependencies: String.UTF8View.
    static func isIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 1024 && !id.utf8.contains(0)
    }

    /// - Input: expected persisted session directory.
    /// - Output: true for a bounded byte string, including valid empty directory.
    /// - What: never interpret, normalize, or access a filesystem path.
    /// - Dependencies: String.UTF8View.
    static func isDirectory(_ directory: String) -> Bool {
        directory.utf8.count <= 4096 && !directory.utf8.contains(0)
    }

    /// - Input: exact prepared connection within a serialized read.
    /// - Output: conservative write stamp or nil.
    /// - What: same-connection total changes plus other-connection observation,
    ///   not a global version or permission to reuse stale page data.
    /// - Dependencies: SQLite totalChanges, PRAGMA data_version.
    static func readStamp(_ connection: Connection) throws -> PassiveVisualHistoryReadStamp? {
        guard let version = try connection.scalar("PRAGMA main.data_version") as? Int64,
              version >= 0, connection.totalChanges >= 0 else { return nil }
        return .init(totalChanges: connection.totalChanges, dataVersion: version)
    }

    /// - Input: exact saved session, expected project root and saved working directory.
    /// - Output: true only for the same persisted owner.
    /// - What: use the canonical session→project path plus any stored route;
    ///   the reserved standalone owner has only its exact sentinel root.
    ///   Never normalize a path, infer ownership from a working directory,
    ///   access a project file or update a route.
    /// - Dependencies: sessions, projects, session_routes, strictText.
    static func ownsSession(_ connection: Connection, sessionID: String, projectRoot: String,
                            directory: String) throws -> Bool {
        let statement = try connection.prepare("""
            SELECT CASE WHEN typeof(s.directory) = 'text' AND length(CAST(s.directory AS BLOB)) <= 4096
                        THEN CAST(s.directory AS BLOB) END,
                   CASE WHEN typeof(s.project_id) = 'text' AND length(CAST(s.project_id AS BLOB)) <= 4096
                        THEN CAST(s.project_id AS BLOB) END,
                   CASE WHEN typeof(p.path) = 'text' AND length(CAST(p.path AS BLOB)) <= 4096
                        THEN CAST(p.path AS BLOB) END,
                   r.session_id IS NOT NULL,
                   CASE WHEN typeof(r.project_path) = 'text' AND length(CAST(r.project_path AS BLOB)) <= 4096
                        THEN CAST(r.project_path AS BLOB) END
            FROM sessions s LEFT JOIN projects p ON p.id = s.project_id COLLATE BINARY
            LEFT JOIN session_routes r ON r.session_id = s.id COLLATE BINARY
            WHERE s.id = ? COLLATE BINARY
            """, [sessionID])
        let rows = try SQLiteSafeQuery.rows(statement)
        guard rows.count == 1, let row = rows.first, row.count == 5,
              let storedDirectory = strictText(row[0]), storedDirectory.utf8.elementsEqual(directory.utf8),
              let projectID = strictText(row[1]), !projectID.isEmpty,
              let hasRoute = bit(row[3]) else { return false }
        let ownerRoot: String
        if projectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8) {
            ownerRoot = ChatSession.standaloneProjectKey
        } else {
            guard let path = strictText(row[2]), !path.isEmpty else { return false }
            ownerRoot = path
        }
        guard ownerRoot.utf8.elementsEqual(projectRoot.utf8) else { return false }
        if hasRoute {
            guard let route = strictText(row[4]), route.utf8.elementsEqual(ownerRoot.utf8) else { return false }
        }
        return true
    }

    /// - Input: exact session, metadata filter/order and small positive limit.
    /// - Output: ordered validated positions or nil for invalid stored keys.
    /// - What: use indexed session/role/created_at order without payload reads.
    /// - Dependencies: positionColumns, decodePosition.
    static func positions(_ connection: Connection, sessionID: String, userOnly: Bool,
                          newestFirst: Bool, limit: Int) throws -> [LocalDisplayHistoryPosition]? {
        let role = userOnly ? " AND role = 'user' COLLATE BINARY" : ""
        let order = newestFirst ? "DESC" : "ASC"
        let rows = try SQLiteSafeQuery.rows(try connection.prepare("""
            SELECT \(positionColumns) FROM messages WHERE session_id = ? COLLATE BINARY\(role)
            ORDER BY created_at \(order), rowid \(order) LIMIT ?
            """, [sessionID, Int64(limit)]))
        let result = rows.compactMap(decodePosition)
        guard result.count == rows.count, result.count <= limit,
              zip(result, result.dropFirst()).allSatisfy({
                newestFirst ? less($0.1, $0.0) : less($0.0, $0.1)
              }) else { return nil }
        return result
    }

    struct ResidentPosition {
        let position: LocalDisplayHistoryPosition
        let key: PassiveVisualHistoryResidentKey
    }

    /// - Input: exact persisted owner and positive bounded resident suffix size.
    /// - Output: ordered latest keys/roles/positions, with no body or part bytes.
    /// - What: use the existing indexed tail order, even for same-second rows;
    ///   no normalized ID or unconstrained projection.
    /// - Dependencies: positionColumns, strictText and decodePosition.
    static func residentTail(_ connection: Connection, sessionID: String, count: Int)
        throws -> [ResidentPosition]? {
        let rows = try SQLiteSafeQuery.rows(try connection.prepare("""
            SELECT \(positionColumns),
                   CASE WHEN typeof(role) = 'text' AND length(CAST(role AS BLOB)) <= 32
                        THEN CAST(role AS BLOB) END
            FROM messages WHERE session_id = ? COLLATE BINARY
            ORDER BY created_at DESC, rowid DESC LIMIT ?
            """, [sessionID, Int64(count)]))
        return decodeResidentPositions(rows, count: count)
    }

    /// - Input: exact previously verified first resident key and bounded count (including it).
    /// - Output: ascending adjacent metadata keys ending at that exact current position.
    /// - What: indexed keyset scan of at most 41 rows; no COUNT, OFFSET,
    ///   earlier resident bodies, part data or unbounded previous key scan.
    /// - Dependencies: exact tuple order, strict key/role decoder.
    static func residentPredecessors(_ connection: Connection, sessionID: String,
                                     through anchor: LocalDisplayHistoryPosition, count: Int)
        throws -> [ResidentPosition]? {
        guard (1...41).contains(count), isIdentifier(anchor.id) else { return nil }
        let rows = try SQLiteSafeQuery.rows(try connection.prepare("""
            SELECT \(positionColumns),
                   CASE WHEN typeof(role) = 'text' AND length(CAST(role AS BLOB)) <= 32
                        THEN CAST(role AS BLOB) END
            FROM messages WHERE session_id = ? COLLATE BINARY
              AND (created_at, rowid) <= (?, ?)
            ORDER BY created_at DESC, rowid DESC LIMIT ?
            """, [sessionID, anchor.createdAt, anchor.rowID, Int64(count)]))
        guard let decoded = decodeResidentPositions(rows, count: count),
              let last = decoded.last, exactPosition(last.position, anchor) else { return nil }
        return decoded
    }

    /// - Input: descending bounded actual SQLite metadata rows and required row count.
    /// - Output: strict ascending positions/keys or nil.
    /// - What: identical decoder for initial full-tail proof and keyset continuation.
    /// - Dependencies: decodePosition, strictText and total tuple ordering.
    private static func decodeResidentPositions(_ rows: [[Binding?]], count: Int) -> [ResidentPosition]? {
        let decoded = rows.compactMap { row -> ResidentPosition? in
            guard row.count == 4, let position = decodePosition(Array(row.prefix(3))),
                  let role = strictText(row[3]), ["user", "assistant", "system"].contains(role) else { return nil }
            return .init(position: position, key: .init(id: position.id, role: role))
        }
        guard decoded.count == rows.count, decoded.count == count,
              zip(decoded, decoded.dropFirst()).allSatisfy({ less($0.1.position, $0.0.position) }) else { return nil }
        return Array(decoded.reversed())
    }

    /// - Input: exact session owner.
    /// - Output: absolute message count, not an array of historical bodies.
    /// - What: prove the original local canonical window start against indexed metadata.
    /// - Dependencies: SQLite COUNT and exact session binding.
    static func absoluteCount(_ connection: Connection, sessionID: String) throws -> Int? {
        let raw = try connection.scalar("SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY",
                                        [sessionID])
        guard let count = raw as? Int64, count >= 0 else { return nil }
        return Int(exactly: count)
    }

    /// - Input: exact ordered inclusive bounds within one session.
    /// - Output: numeric logical row count; never materializes rows.
    /// - What: narrow same-second rowid ranges or disjoint indexed start,
    ///   middle and end timestamp ranges preserve the exact tuple order.
    /// - Dependencies: SQLite COUNT and exact tuple ordering.
    static func rangeCount(_ connection: Connection, sessionID: String,
                           lower: LocalDisplayHistoryPosition, upper: LocalDisplayHistoryPosition) throws -> Int? {
        guard inRange(lower, lower: lower, upper: upper) else { return nil }
        let value: Binding?
        if lower.createdAt == upper.createdAt {
            value = try connection.scalar("""
                SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                AND created_at = ? AND rowid >= ? AND rowid <= ?
                """, [sessionID, lower.createdAt, lower.rowID, upper.rowID])
        } else {
            value = try connection.scalar("""
                SELECT
                  (SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                   AND created_at = ? AND rowid >= ?)
                + (SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                   AND created_at > ? AND created_at < ?)
                + (SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                   AND created_at = ? AND rowid <= ?)
                """, [sessionID, lower.createdAt, lower.rowID,
                      sessionID, lower.createdAt, upper.createdAt,
                      sessionID, upper.createdAt, upper.rowID])
        }
        guard let count = value as? Int64, count >= 0 else { return nil }
        return Int(exactly: count)
    }

    /// - Input: an issued optional page cursor and the exact session.
    /// - Output: true only if the persisted cursor key still exists byte-for-byte.
    /// - What: no trusting timestamps, rowid or normalized IDs by themselves.
    /// - Dependencies: positionColumns and decodePosition.
    static func validCursor(_ connection: Connection, sessionID: String,
                            cursor: PassiveVisualHistoryCursor?) throws -> Bool {
        guard let cursor else { return true }
        let key = cursor.position
        let rows = try SQLiteSafeQuery.rows(try connection.prepare("""
            SELECT \(positionColumns) FROM messages
            WHERE session_id = ? COLLATE BINARY AND id = ? COLLATE BINARY AND created_at = ? AND rowid = ?
            """, [sessionID, key.id, key.createdAt, key.rowID]))
        guard rows.count == 1, let row = rows.first, let stored = decodePosition(row) else { return false }
        return exactPosition(stored, key)
    }

    /// - Input: exact in-range preparation and a bounded keyset request.
    /// - Output: at most the requested rows of positions, flags and payload sizes.
    /// - What: only the materialized selected keys drive payload-size and part
    ///   metadata checks; rows outside the viewport do not load bodies.
    /// - Dependencies: SQLite indexed tuple keys and metadata projection.
    static func pageMetadata(_ connection: Connection, sessionID: String,
                             lower: LocalDisplayHistoryPosition, upper: LocalDisplayHistoryPosition,
                             direction: PassiveVisualHistoryPageDirection, cursor: PassiveVisualHistoryCursor?,
                             count: Int, includePreviewText: Bool = true) throws -> [Metadata]? {
        let older = direction == .older
        let order = older ? "DESC" : "ASC"
        let comparator = older ? "<" : ">"
        var bindings: [Binding?] = [sessionID, lower.createdAt, lower.rowID, upper.createdAt, upper.rowID]
        var cursorClause = ""
        if let cursor {
            cursorClause = " AND (created_at, rowid) \(comparator) (?, ?)"
            bindings += [cursor.position.createdAt, cursor.position.rowID]
        }
        bindings.append(Int64(count))
        let rows = try SQLiteSafeQuery.rows(try connection.prepare("""
            WITH picked AS MATERIALIZED (
                SELECT rowid AS key, created_at FROM messages
                WHERE session_id = ? COLLATE BINARY
                AND (created_at, rowid) >= (?, ?) AND (created_at, rowid) <= (?, ?)\(cursorClause)
                ORDER BY created_at \(order), rowid \(order) LIMIT ?
            )
            \(metadataProjection(includePreviewText: includePreviewText))
            """, bindings))
        let decoded = rows.compactMap { decodeMetadata($0, sessionID: sessionID) }
        guard decoded.count == rows.count, decoded.count == count,
              zip(decoded, decoded.dropFirst()).allSatisfy({ less($0.0.position, $0.1.position) }),
              decoded.allSatisfy({ inRange($0.position, lower: lower, upper: upper) }) else { return nil }
        return decoded
    }

    /// - Input: exact issued row key and persisted session ID.
    /// - Output: preflight metadata for that row only, or nil.
    /// - What: materialize at most one exact key before inspecting bounded visible
    ///   payload sizes; no OFFSET, normalized alias, other row or heavy payload.
    /// - Dependencies: rowid lookup, metadataProjection and strict metadata decode.
    static func rowMetadata(_ connection: Connection, sessionID: String, position: LocalDisplayHistoryPosition)
        throws -> Metadata? {
        let rows = try SQLiteSafeQuery.rows(try connection.prepare("""
            WITH picked AS MATERIALIZED (
                SELECT rowid AS key, created_at FROM messages
                WHERE rowid = ? AND session_id = ? COLLATE BINARY
                  AND id = ? COLLATE BINARY AND created_at = ? LIMIT 1
            )
            \(metadataProjection(includePreviewText: true))
            """, [position.rowID, sessionID, position.id, position.createdAt]))
        guard rows.count == 1, let row = rows.first,
              let metadata = decodeMetadata(row, sessionID: sessionID),
              exactPosition(metadata.position, position) else { return nil }
        return metadata
    }

    // The only fields inspected outside the selected keyset are message-table
    // index keys. Correlated part queries count/size text parts of picked rows,
    // never select other part payloads or any tool arguments/results.
    /// - Input: whether this bounded page requests independent preview text.
    /// - Output: fixed SQLite projection for exact metadata and optional byte counts.
    /// - What: the ordinary receipt mode never inspects message prose or parts.
    /// - Dependencies: the base positional keys and typed metadata decoder.
    private static func metadataProjection(includePreviewText: Bool) -> String {
        // Receipt-only ordinary stitching never selects prose or visits the
        // part table. Only the bounded, exact lite decoder reads that payload.
        let payloadFields = includePreviewText ? """
               CASE WHEN typeof(m.content) = 'text' THEN length(CAST(m.content AS BLOB)) ELSE -1 END,
               m.reasoning IS NOT NULL, m.metadata IS NOT NULL,
               (SELECT COUNT(*) FROM message_parts p WHERE p.message_id = m.id COLLATE BINARY
                    AND p.type = 'text' COLLATE BINARY),
               COALESCE((SELECT SUM(length(CAST(p.content AS BLOB))) FROM message_parts p
                    WHERE p.message_id = m.id COLLATE BINARY AND p.type = 'text' COLLATE BINARY
                    AND typeof(p.content) = 'text'), 0),
               (SELECT COUNT(*) FROM message_parts p WHERE p.message_id = m.id COLLATE BINARY
                    AND p.type = 'text' COLLATE BINARY
                    AND (typeof(p.content) <> 'text' OR typeof(p.sequence_order) <> 'integer')),
               EXISTS(SELECT 1 FROM message_parts p WHERE p.message_id = m.id COLLATE BINARY
                    AND (typeof(p.type) <> 'text' OR p.type <> 'text' COLLATE BINARY))
        """ : "0, 0, m.metadata IS NOT NULL, 0, 0, 0, 0"
        return """
        SELECT CASE WHEN typeof(m.id) = 'text' AND length(CAST(m.id AS BLOB)) <= 1024
                    THEN CAST(m.id AS BLOB) END,
               CASE WHEN typeof(m.session_id) = 'text' AND length(CAST(m.session_id AS BLOB)) <= 1024
                    THEN CAST(m.session_id AS BLOB) END,
               CASE WHEN typeof(m.role) = 'text' AND length(CAST(m.role AS BLOB)) <= 32
                    THEN CAST(m.role AS BLOB) END,
               m.created_at, m.rowid, m.is_finished, m.is_streaming,
               \(payloadFields)
        FROM picked CROSS JOIN messages m ON m.rowid = picked.key
        ORDER BY m.created_at, m.rowid
        """
    }

    /// - Input: one selected bounded metadata row.
    /// - Output: exact key, owner, flags and sizes or nil.
    /// - What: reject invalid keys, type/role values and malformed status flags.
    /// - Dependencies: strictText and SQLite binding types.
    private static func decodeMetadata(_ row: [Binding?], sessionID: String) -> Metadata? {
        guard row.count == 14, let id = strictText(row[0]), isIdentifier(id),
              let owner = strictText(row[1]), owner.utf8.elementsEqual(sessionID.utf8),
              let role = strictText(row[2]), ["user", "assistant", "system"].contains(role),
              let time = row[3] as? Int64, let rowID = row[4] as? Int64,
              let finished = bit(row[5]), let streaming = bit(row[6]),
              let fallback = row[7] as? Int64, fallback >= 0,
              let reasoning = bit(row[8]), let metadata = bit(row[9]),
              let textCount = row[10] as? Int64, textCount >= 0,
              let textBytes = row[11] as? Int64, textBytes >= 0,
              let invalid = row[12] as? Int64, (0...textCount).contains(invalid),
              let other = bit(row[13]) else { return nil }
        return .init(position: .init(id: id, createdAt: time, rowID: rowID), role: role,
            finished: finished, streaming: streaming, fallbackBytes: fallback, hasReasoning: reasoning,
            hasMetadata: metadata, textCount: textCount, textBytes: textBytes, badTextCount: invalid,
            hasOtherParts: other)
    }

    /// - Input: one persisted bit.
    /// - Output: true or false, or nil if corrupted.
    /// - What: no inferred successful/unfinished outcome.
    /// - Dependencies: SQLite binding type.
    private static func bit(_ value: Binding?) -> Bool? {
        guard let value = value as? Int64, value == 0 || value == 1 else { return nil }
        return value == 1
    }

    /// - Input: strictly bounded position row.
    /// - Output: exact key or nil; no lossy replacement.
    /// - What: enforce bounded ID and integer ordering tuple.
    /// - Dependencies: strictText.
    private static func decodePosition(_ row: [Binding?]) -> LocalDisplayHistoryPosition? {
        guard row.count == 3, let id = strictText(row[0]), isIdentifier(id),
              let time = row[1] as? Int64, let key = row[2] as? Int64 else { return nil }
        return .init(id: id, createdAt: time, rowID: key)
    }

    /// - Input: two positions.
    /// - Output: strict SQLite total-order comparison.
    /// - What: compare tuple, not Unicode-normalized IDs.
    /// - Dependencies: Int64.
    static func less(_ a: LocalDisplayHistoryPosition, _ b: LocalDisplayHistoryPosition) -> Bool {
        a.createdAt < b.createdAt || (a.createdAt == b.createdAt && a.rowID < b.rowID)
    }

    /// - Input: persisted position and inclusive ordered range.
    /// - Output: true only for a position inside the range.
    /// - What: position ownership is independently validated by SQL.
    /// - Dependencies: less.
    static func inRange(_ position: LocalDisplayHistoryPosition, lower: LocalDisplayHistoryPosition,
                        upper: LocalDisplayHistoryPosition) -> Bool {
        !less(position, lower) && !less(upper, position)
    }

    /// - Input: two persisted positions.
    /// - Output: exact key identity; never canonical Unicode equivalence.
    /// - What: includes timestamp, rowid and ID bytes.
    /// - Dependencies: String.UTF8View.
    static func exactPosition(_ a: LocalDisplayHistoryPosition, _ b: LocalDisplayHistoryPosition) -> Bool {
        a.createdAt == b.createdAt && a.rowID == b.rowID && a.id.utf8.elementsEqual(b.id.utf8)
    }

    /// - Input: bounded SQLite blob.
    /// - Output: original valid UTF8 text or nil.
    /// - What: reject NUL and malformed UTF8 without lossy substitution.
    /// - Dependencies: Blob and String byte initializer.
    static func strictText(_ value: Binding?) -> String? {
        guard let blob = value as? Blob, !blob.bytes.contains(0),
              let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { return nil }
        return text
    }
}

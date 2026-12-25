import Foundation
import SQLite
import MyCoderCore

/// Already stored memory metadata with an actual same-chat source association.
/// Source role/time are from the existing source row, not an immutable
/// historical capture or attribution of the entire memory preview.
package struct PassiveStoredProjectMemory: Equatable, Sendable {
    package enum Kind: String, Equatable, Sendable {
        case fact, decision, preference, task
    }

    package enum SourceRole: String, Equatable, Sendable {
        case user, assistant, system
    }

    package struct Row: Identifiable, Equatable, Sendable {
        package let id: Int64
        package let recordedKind: Kind?
        package let preview: String?
        package let previewTruncated: Bool
        package let sourceMessageID: String
        package let sourceRole: SourceRole?
        package let sourceMessageUTC: String?
        package let recordedCreatedUTC: String?
        package let recordedUpdatedUTC: String?
    }

    // Reuse the already established exact selected project/chat read scope
    // from the passive file journal; this is never an active context owner.
    package let scope: PassiveRecordedFileJournalScope
    package let generation: DatabaseStartupReadReceipt
    package let rows: [Row]
    package let hasEarlierRecords: Bool
    package let hasOmittedInvalidSources: Bool
    package let search: PassiveStoredMemorySearchQuery?
}

extension DatabaseManager {
    /// - Input: exact selected project/chat and already prepared database generation.
    /// - Output: bounded stored-memory preview with existing same-chat source metadata, or nil.
    /// - What: reads existing rows only; no memory mining, schema creation, database
    ///   opening, message bodies, file/tag payloads or context construction.
    /// - Dependencies: exact namespace, prepared connection and SQLite read snapshot.
    package func readPassiveStoredProjectMemory(
        scope: PassiveRecordedFileJournalScope, expectedGeneration: DatabaseStartupReadReceipt,
        search: PassiveStoredMemorySearchQuery? = nil
    ) throws -> PassiveStoredProjectMemory? {
        guard let connection = db, preparedReceipt(for: connection) == expectedGeneration else { return nil }
        let table = ProjectTableNamespace.tableName(projectID: scope.projectRoot, base: "memory_chunks")
        var result: PassiveStoredProjectMemory?
        try connection.transaction(.deferred) {
            guard try Self.storedMemoryOwnerExists(connection: connection, scope: scope, table: table) else { return }
            let raw = try Self.storedMemoryRows(connection: connection, scope: scope, table: table, search: search)
            let rows = raw.prefix(50).compactMap { Self.storedMemoryProjection($0, search: search) }
            result = .init(scope: scope, generation: expectedGeneration, rows: rows,
                hasEarlierRecords: raw.count > 50,
                hasOmittedInvalidSources: search == nil && rows.count < min(raw.count, 50), search: search)
        }
        guard preparedReceipt(for: connection) == expectedGeneration else { return nil }
        return result
    }

    /// - Input: exact selected global session and expected existing memory namespace.
    /// - Output: true only for the same project/directory and existing table.
    /// - What: missing or foreign scope is unavailable, not an empty memory set.
    /// - Dependencies: prepared connection's sessions and SQLite table catalog.
    private static func storedMemoryOwnerExists(connection: Connection, scope: PassiveRecordedFileJournalScope,
                                                table: String) throws -> Bool {
        let owner = try connection.prepare("""
            SELECT 1 FROM sessions WHERE id = ? COLLATE BINARY
              AND project_id = ? COLLATE BINARY AND directory = ? COLLATE BINARY LIMIT 1
            """, [scope.sessionID, scope.projectRoot, scope.projectRoot])
        guard try !SQLiteSafeQuery.rows(owner).isEmpty else { return false }
        let existing = try connection.prepare("""
            SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? COLLATE BINARY LIMIT 1
            """, [table])
        return try !SQLiteSafeQuery.rows(existing).isEmpty
    }

    /// - Input: verified namespace, exact selected chat and optional explicit literal search.
    /// - Output: latest 51 matching stored rows with actual same-chat source.
    /// - What: never returns other chats or unassociated records; the source
    ///   role/date are metadata only, and no message text or file/tag data is selected.
    /// - Dependencies: existing memory namespace, same-session BINARY source join.
    private static func storedMemoryRows(connection: Connection, scope: PassiveRecordedFileJournalScope,
                                         table: String, search: PassiveStoredMemorySearchQuery?) throws -> [[Binding?]] {
        let predicate = search == nil ? "" : """
            AND CASE WHEN typeof(c.text) = 'text' AND length(CAST(c.text AS BLOB)) <= 4096
                THEN instr(CAST(c.text AS BLOB), CAST(? AS BLOB)) ELSE 0 END > 0
            """
        var bindings: [Binding?] = [scope.projectRoot, scope.sessionID]
        if let search { bindings.append(search.literal) }
        let statement = try connection.prepare("""
            SELECT c.rowid,
              CASE WHEN typeof(c.kind) = 'text' AND length(CAST(c.kind AS BLOB)) <= 64 THEN CAST(c.kind AS BLOB) END,
              CASE WHEN typeof(c.text) = 'text' AND length(CAST(c.text AS BLOB)) <= 4096 THEN CAST(c.text AS BLOB) END,
              CASE WHEN typeof(m.id) = 'text' AND length(CAST(m.id AS BLOB)) <= 1024 THEN CAST(m.id AS BLOB) END,
              CASE WHEN typeof(m.role) = 'text' AND length(CAST(m.role AS BLOB)) <= 32 THEN CAST(m.role AS BLOB) END,
              m.created_at, c.created_at, c.updated_at
            FROM "\(table)" AS c JOIN messages AS m ON c.source_message_id COLLATE BINARY = m.id COLLATE BINARY
            WHERE c.project_id = ? COLLATE BINARY AND m.session_id = ? COLLATE BINARY
              AND typeof(c.source_message_id) = 'text' AND typeof(m.id) = 'text'
              \(predicate)
            ORDER BY c.updated_at DESC, c.rowid DESC LIMIT 51
            """, bindings)
        return try SQLiteSafeQuery.rows(statement)
    }

    /// - Input: selected bounded raw memory/source metadata row.
    /// - Output: only its printable stored preview and explicit uncertain fields.
    /// - What: no actor inference; stored category and source role are distinct.
    /// - Dependencies: strict BLOB decoding and existing display redactor.
    private static func storedMemoryProjection(_ row: [Binding?], search: PassiveStoredMemorySearchQuery?)
        -> PassiveStoredProjectMemory.Row? {
        guard row.count == 8, let id = row[0] as? Int64,
              let sourceID = storedMemoryText(row[3]), !sourceID.isEmpty, sourceID.utf8.count <= 1_024,
              !sourceID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let kind = storedMemoryText(row[1]).flatMap(PassiveStoredProjectMemory.Kind.init(rawValue:))
        let role = storedMemoryText(row[4]).flatMap(PassiveStoredProjectMemory.SourceRole.init(rawValue:))
        let preview: String? = storedMemoryText(row[2]).flatMap { text in
            guard !text.unicodeScalars.contains(where: { scalar in
                CharacterSet.controlCharacters.contains(scalar)
                    && scalar.value != 0x09 && scalar.value != 0x0A && scalar.value != 0x0D
            }), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return SecretRedactor.redact(text)
        }
        let display: String?
        let abbreviated: Bool
        if let search {
            guard let preview, let excerpt = search.excerpt(in: preview) else { return nil }
            display = excerpt.0
            abbreviated = excerpt.1
        } else {
            abbreviated = preview.map { $0.count > 512 } == true
            display = preview.map { abbreviated ? String($0.prefix(512)) + "…" : $0 }
        }
        return .init(id: id, recordedKind: kind, preview: display, previewTruncated: abbreviated,
            sourceMessageID: SecretRedactor.redact(sourceID), sourceRole: role,
            sourceMessageUTC: (row[5] as? Int64).flatMap(storedMemoryUTC),
            recordedCreatedUTC: (row[6] as? Int64).flatMap(storedMemoryUTC),
            recordedUpdatedUTC: (row[7] as? Int64).flatMap(storedMemoryUTC))
    }

    /// - Input: bounded SQLite raw TEXT projected as BLOB.
    /// - Output: exact valid UTF8 without embedded NUL, or unknown.
    /// - What: avoids C-string truncation and replacement-character aliasing.
    /// - Dependencies: Blob bytes and strict UTF8 decoding.
    private static func storedMemoryText(_ value: Binding?) -> String? {
        guard let blob = value as? Blob, blob.bytes.count <= 4_096,
              !blob.bytes.contains(0), let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { return nil }
        return text
    }

    /// - Input: recorded Unix seconds. - Output: UTC or unknown.
    /// - What: no substituted current date. - Dependencies: Foundation date formatter.
    private static func storedMemoryUTC(_ seconds: Int64) -> String? {
        guard (-62_135_596_800...253_402_300_799).contains(seconds) else { return nil }
        return Date.ISO8601FormatStyle(timeZone: .gmt).format(Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}

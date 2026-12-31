import Foundation
import SQLite

/// Bounded, read-only checks for a database that has finished its setup.
/// They prove startup reads, not full database integrity or app readiness.
enum DatabaseStartupReadVerification {
    enum Failure: Error {
        case unexpectedSchemaVersion
        case missingSearchStructure
    }

    /// - Input: the candidate connection and the exact schema version required by this build.
    /// - Output: nothing; throws if the version, named search structure, or reads fail.
    /// - What: reads metadata and at most one row of each history table or FTS result.
    /// - Dependencies: SQLite.swift.
    static func verify(_ db: Connection, schemaVersion: Int) throws {
        let current = try db.scalar("SELECT MAX(version) FROM schema_version") as? Int64
        guard current == Int64(schemaVersion) else { throw Failure.unexpectedSchemaVersion }

        _ = try db.scalar("SELECT id FROM sessions LIMIT 1")
        _ = try db.scalar("SELECT id, session_id, is_finished FROM messages LIMIT 1")
        _ = try db.scalar("SELECT message_id, sequence_order FROM message_parts LIMIT 1")

        let searchTable = try db.scalar("""
            SELECT type FROM pragma_table_list('messages_fts')
            WHERE schema = 'main' AND name = 'messages_fts'
            """) as? String
        let searchTriggers = try db.scalar("""
            SELECT COUNT(*) FROM sqlite_schema WHERE type = 'trigger'
            AND tbl_name = 'messages' AND name IN ('messages_ai', 'messages_ad', 'messages_au')
            """) as? Int64
        guard searchTable == "virtual", searchTriggers == 3 else { throw Failure.missingSearchStructure }

        // FTS5 exposes rank. MATCH must execute against the index, not just
        // compile. Use an ephemeral token, never actual chat content.
        let token = "mycoderstartup" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        _ = try db.scalar("SELECT rank FROM messages_fts WHERE messages_fts MATCH ? LIMIT 1", token)
        if schemaVersion >= 11 { try VersionedSkillCatalogSchema.verify(on: db) }
        if schemaVersion >= 12 { try VersionedSkillReferenceSchema.verify(on: db) }
        if schemaVersion >= 13 { try PersonalSkillNoteSchema.verify(on: db) }
        if schemaVersion >= 14 { try VersionedSkillShelfSchema.verify(on: db) }
        if schemaVersion >= 15 { try OrdinaryWireLedgerSchema.verify(on: db) }
        if schemaVersion >= 16 { try OrdinaryCompactionArchiveSchema.verify(on: db) }
        if schemaVersion >= 17 { try ProjectRemoteTargetSchema.verify(on: db) }
        if schemaVersion >= 18 { try RoutedSessionIncarnationSchema.verify(on: db) }
    }
}

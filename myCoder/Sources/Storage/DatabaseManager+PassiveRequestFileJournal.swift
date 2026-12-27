import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: exact selected owner, prepared generation and saved assistant ID.
    /// - Output: at most 50 proven operations for that source, or nil for unavailable authority.
    /// - What: filters the source before the cap, then revalidates every bounded candidate.
    /// - Dependencies: existing journal namespace, strict parsers and one deferred snapshot.
    package func readPassiveRequestFileJournal(scope: PassiveRecordedFileJournalScope,
                                               expectedGeneration: DatabaseStartupReadReceipt,
                                               assistantID: String) throws -> PassiveRecordedFileJournal? {
        guard let connection = db, preparedReceipt(for: connection) == expectedGeneration,
              !assistantID.isEmpty, assistantID.utf8.count <= 1_024, !assistantID.utf8.contains(0),
              !assistantID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        let table = ProjectTableNamespace.tableName(projectID: scope.projectRoot, base: "undo_stack")
        var result: PassiveRecordedFileJournal?
        try connection.transaction(.deferred) {
            guard try Self.journalOwnerExists(connection: connection, scope: scope, table: table),
                  let source = try Self.requestJournalSource(connection, scope: scope, id: assistantID) else { return }
            result = try Self.requestJournalRows(connection, scope: scope, table: table,
                assistantID: assistantID, source: source, generation: expectedGeneration)
        }
        guard preparedReceipt(for: connection) == expectedGeneration else { return nil }
        return result
    }

    /// - Input: existing source proof, owner, table and generation.
    /// - Output: bounded exact-source rows and scoped completeness flags.
    /// - What: SQL selects only candidate IDs; strict Swift validation precedes the 50-row output limit.
    /// - Dependencies: JSON1 guarded by size/validity checks, throwing statement iteration and existing parser.
    private static func requestJournalRows(_ connection: Connection, scope: PassiveRecordedFileJournalScope,
                                           table: String, assistantID: String, source: JournalSourceMetadata,
                                           generation: DatabaseStartupReadReceipt) throws -> PassiveRecordedFileJournal {
        let statement = try connection.prepare("""
            SELECT u.rowid, CAST(u.action_type AS BLOB),
              CASE WHEN typeof(u.target_path)='text' AND length(CAST(u.target_path AS BLOB))<=4096 THEN CAST(u.target_path AS BLOB) END,
              u.created_at,
              CASE WHEN typeof(u.metadata)='text' AND length(CAST(u.metadata AS BLOB))<=4096 THEN CAST(u.metadata AS BLOB) END,
              CASE WHEN typeof(u.can_undo)='integer' AND u.can_undo IN (0,1) THEN u.can_undo END
            FROM "\(table)" u WHERE u.session_id=? COLLATE BINARY
              AND typeof(u.action_type)='text' AND u.action_type COLLATE BINARY IN ('write_file','append_file','edit_file')
              AND EXISTS (SELECT 1 FROM json_each(CASE WHEN typeof(u.metadata)='text' AND length(CAST(u.metadata AS BLOB))<=4096
                 THEN CASE WHEN json_valid(u.metadata) THEN u.metadata ELSE '{}' END ELSE '{}' END) j
                 WHERE j.key='messageId' COLLATE BINARY AND j.type='text' AND j.value=? COLLATE BINARY)
            ORDER BY u.created_at DESC, u.rowid DESC LIMIT 513
            """, [scope.sessionID, assistantID])
        var rows: [PassiveRecordedFileJournal.Row] = []
        var inspected = 0
        var omitted = false, earlier = false
        while let raw = try statement.failableNext() {
            guard inspected < 512 else {
                omitted = true
                break
            }
            inspected += 1
            let projected = Self.projectRequestJournalRow(raw, scope: scope, assistantID: assistantID, source: source)
            omitted = omitted || projected.omitted
            guard let row = projected.row else { continue }
            guard rows.count < 50 else {
                earlier = true
                break
            }
            rows.append(row)
        }
        return .init(scope: scope, generation: generation, rows: rows,
                     hasEarlierRecords: earlier, hasOmittedPaths: omitted)
    }
}

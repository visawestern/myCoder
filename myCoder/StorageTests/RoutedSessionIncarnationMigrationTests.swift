import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Routed incarnation v18 migration", .serialized)
struct RoutedSessionIncarnationMigrationTests {
    private enum Scenario: CaseIterable, Sendable {
        case success, stampRefused, invalidRetainedBackup, malformedLibraryBackup
    }

    @Test("Actual isolated v17 file migrates to v18 without changing chat data; failed installation is atomic",
          arguments: Scenario.allCases)
    private func actualV17Migration(scenario: Scenario) throws {
        let scratch = try TestDatabaseScratch.directory("routed-incarnation-v18")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backup = url.appendingPathExtension("pre-v18-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let root = "/synthetic/routed-incarnation-v18"
        let sessionID = "synthetic-chat"
        let text = "Original source history"
        let draft = "Original source draft"
        let attachments = "Original opaque attachment bytes"
        let message = "synthetic-human"
        try #require(db.startupReadReceipt != nil)
        try db.insertProject(id: root, name: "Synthetic", path: root, stableId: "synthetic-v18-project")
        try db.insertSession(id: sessionID, projectId: root, title: "Original", directory: root)
        try db.insertMessage(id: message, sessionId: sessionID, role: "user", content: text)
        try #require(try db.setSessionDraft(sessionId: sessionID, text: draft, attachmentsJSON: attachments))
        do {
            let sql = try #require(db.db)
            try DatabaseStartupReadVerification.verify(sql, schemaVersion: 18)
            // Construct the actual previous schema, not a new-version file with only a changed stamp.
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>17")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(17,1704067200)")
            try DatabaseStartupReadVerification.verify(sql, schemaVersion: 17)
            if scenario == .malformedLibraryBackup {
                let outcome = try MigrationBackupWriter.write(from: sql, at: url, to: backup)
                try #require(outcome == .published)
            }
            if scenario == .stampRefused {
                try sql.execute("""
                    CREATE TRIGGER synthetic_reject_v18 BEFORE INSERT ON schema_version WHEN NEW.version=18
                    BEGIN SELECT RAISE(ABORT,'synthetic v18 stamp refusal'); END
                    """)
            }
        }
        db.disconnectForReset()
        let invalid = Data("Synthetic invalid v17 backup".utf8)
        if scenario == .invalidRetainedBackup { try invalid.write(to: backup) }
        let invalidBytes: Data
        if scenario == .malformedLibraryBackup {
            // Real stamped v17 backup with an earlier shelf table missing.
            try Connection(backup.path).execute("DROP TABLE main.versioned_skill_shelf_hidden")
            invalidBytes = try Data(contentsOf: backup)
        } else {
            invalidBytes = invalid
        }
        db.reopenAfterReset()
        var preservedBackup: Data?
        if scenario != .success {
            #expect(db.startupReadReceipt == nil)
            do {
                let sql = try #require(db.db)
                #expect(try sql.scalar("SELECT MAX(version) FROM main.schema_version") as? Int64 == 17)
                try RoutedSessionIncarnationSchema.requireUninstalled(on: sql)
                try assertOriginal(sql, sessionID: sessionID, message: message, text: text, draft: draft,
                    attachments: attachments)
                if scenario == .stampRefused {
                    preservedBackup = try Data(contentsOf: backup)
                    try sql.execute("DROP TRIGGER synthetic_reject_v18")
                } else {
                    #expect(try Data(contentsOf: backup) == invalidBytes)
                    // This exact sacrificial invalid file is the only one removed.
                    try FileManager.default.removeItem(at: backup)
                }
            }
            db.disconnectForReset()
            db.reopenAfterReset()
        }
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        try DatabaseStartupReadVerification.verify(sql, schemaVersion: 18)
        try assertOriginal(sql, sessionID: sessionID, message: message, text: text, draft: draft,
            attachments: attachments)
        let scope = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root,
            expectedGeneration: generation)
        let owner = try #require(try db.captureRoutedProjectRegistry(scope))
        #expect(try db.isRoutedProjectRegistryCurrent(owner))
        if let preservedBackup { #expect(try Data(contentsOf: backup) == preservedBackup) }
        let previous = try Connection(backup.path, readonly: true)
        try DatabaseStartupReadVerification.verify(previous, schemaVersion: 17)
        try RoutedSessionIncarnationSchema.requireUninstalled(on: previous)
        try assertOriginal(previous, sessionID: sessionID, message: message, text: text, draft: draft,
            attachments: attachments)
    }

    /// - Input: actual isolated source or its standalone local backup and exact synthetic payload.
    /// - Output: original chat/history/draft bytes still present unchanged.
    /// - What: verify migration did not rewrite authored or draft content or substitute a backup's state.
    /// - Dependencies: exact SQLite BLOB comparisons in a bounded read.
    private func assertOriginal(_ sql: Connection, sessionID: String, message: String, text: String,
        draft: String, attachments: String) throws {
        let row = try SQLiteSafeQuery.rows(sql.prepare("""
            SELECT CAST(m.content AS BLOB),CAST(s.draft_text AS BLOB),CAST(s.draft_attachments AS BLOB)
            FROM main.sessions s JOIN main.messages m ON m.session_id=s.id COLLATE BINARY
            WHERE s.id=? COLLATE BINARY AND m.id=? COLLATE BINARY
            """, sessionID, message))
        let cells = try #require(row.first)
        try #require(row.count == 1 && cells.count == 3)
        let bytes = try cells.map { try #require($0 as? Blob).bytes }
        #expect(bytes == [Array(text.utf8), Array(draft.utf8), Array(attachments.utf8)])
    }
}

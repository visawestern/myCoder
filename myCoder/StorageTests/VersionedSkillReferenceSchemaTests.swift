import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

/// Isolated synthetic schema fixtures. These are not editorial approval,
/// live skill selection or proof of any model use.
@Suite("Additive inert reference note schema", .serialized)
struct VersionedSkillReferenceSchemaTests {
    private let stamp = 1_704_067_200.125

    @Test("v11 to v12 preserves existing guide history, body, current head and chat settings without creating notes")
    func migrateV11() throws {
        let scratch = try TestDatabaseScratch.directory("versioned-reference-migration")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("v11.sqlite")
        let manager = DatabaseManager(preparingAt: url)
        let previousGeneration = try #require(manager.startupReadReceipt)
        let firstBody = Data("# Synthetic original guide".utf8)
        let newerBody = Data("# Synthetic next guide".utf8)
        var originalHead: Int64 = 0
        var originalRevision: Int64 = 0
        var layout: InterfaceLayoutPreferences?
        do {
            let sql = try #require(manager.db)
            let receipts = try manager.importReviewedSkillEditions([
                edition("fixture-guide", version: "1", body: firstBody, head: .ifAbsent),
                edition("fixture-guide", version: "2", body: newerBody, head: .keep)
            ], expectedGeneration: previousGeneration, importedAt: Date(timeIntervalSince1970: stamp))
            try #require(receipts.count == 2)
            originalHead = receipts[0].editionID
            originalRevision = try #require(try revision(sql))
            #expect(try integer(sql, "SELECT edition_id FROM versioned_skill_head") == originalHead)
            try manager.insertProject(id: "fixture", name: "Project", path: "/synthetic-reference-fixture")
            try manager.insertSession(id: "chat", projectId: "fixture", title: "Chat", directory: "/synthetic-reference-fixture")
            try manager.insertMessage(id: "message", sessionId: "chat", role: "user", content: "Saved before v12")
            _ = try manager.loadOrInitializeInterfaceLayout()
            layout = try manager.updateInterfaceLayout(.sidebar, width: 315)
            // Simulate a genuine v11 file: retain every old object and row,
            // remove only empty objects and version stamps newer than v11.
            try VersionedSkillReferenceSchema.dropForExplicitReset(on: sql)
            try sql.execute("DROP TABLE main.versioned_skill_shelf_hidden")
            try sql.execute("DROP TABLE main.versioned_skill_shelf_state")
            try sql.execute("DROP TABLE IF EXISTS main.personal_skill_note")
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>11")
            try sql.run("INSERT INTO schema_version(version,migrated_at) VALUES(11,1704067200)")
        }
        manager.disconnectForReset()
        manager.reopenAfterReset()
        let currentGeneration = try #require(manager.startupReadReceipt)
        #expect(previousGeneration != currentGeneration)
        let sql = try #require(manager.db)
        #expect(try integer(sql, "SELECT MAX(version) FROM schema_version") == Int64(DatabaseManager.schemaVersion))
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_edition") == 2)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_body") == 2)
        #expect(try integer(sql, "SELECT edition_id FROM versioned_skill_head") == originalHead)
        #expect(try integer(sql, "SELECT rowid FROM versioned_skill_search") == originalHead)
        #expect(try revision(sql) == originalRevision)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_reference_note") == 0)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_reference_head") == 0)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_verification") == 0)
        #expect(try sql.scalar("SELECT content FROM messages WHERE id='message'") as? String == "Saved before v12")
        #expect(try manager.readInterfaceLayoutIfPresent() == layout)
        let digest = VersionedSkillCatalogIdentity.digest(firstBody)
        let blob = try #require(try sql.scalar("SELECT markdown_utf8 FROM versioned_skill_body WHERE body_sha256=?", digest) as? Blob)
        #expect(Data(blob.bytes) == firstBody)
        let backupURL = url.appendingPathExtension("pre-v12-backup")
        try #require(FileManager.default.fileExists(atPath: backupURL.path))
        let backup = try Connection(backupURL.path, readonly: true)
        #expect(try integer(backup, "SELECT MAX(version) FROM schema_version") == 11)
        #expect(try integer(backup, "SELECT COUNT(*) FROM versioned_skill_edition") == 2)
        #expect(try integer(backup, "SELECT edition_id FROM versioned_skill_head") == originalHead)
        #expect(try backup.scalar("SELECT 1 FROM sqlite_schema WHERE name='versioned_skill_reference_note'") == nil)
        #expect(try backup.scalar("SELECT content FROM messages WHERE id='message'") as? String == "Saved before v12")
        manager.disconnectForReset()
    }

    @Test("Separate note ownership, append-only history and explicit head changes bump only the catalog revision")
    func noteOwnershipAndRevision() throws {
        let manager = DatabaseManager.createInMemory()
        try #require(manager.isInMemory && manager.dbPath == ":memory:")
        let generation = try #require(manager.startupReadReceipt)
        let sql = try #require(manager.db)
        try sql.execute("PRAGMA foreign_keys=OFF")
        let bodyA = Data("Synthetic guide A".utf8), bodyB = Data("Synthetic guide B".utf8)
        let digestA = VersionedSkillCatalogIdentity.digest(bodyA), digestB = VersionedSkillCatalogIdentity.digest(bodyB)
        let receipts = try manager.importReviewedSkillEditions([
            edition("guide-a", version: "1", body: bodyA, head: .ifAbsent),
            edition("guide-b", version: "1", body: bodyB, head: .ifAbsent)
        ], expectedGeneration: generation)
        let a = receipts[0].editionID, b = receipts[1].editionID
        #expect(digestA != digestB)
        #expect(try sql.scalar("SELECT body_sha256 FROM versioned_skill_edition WHERE edition_id=?", b) as? String == digestB)
        let initialRevision = try #require(try revision(sql))
        let editor = UUID().uuidString
        let noteA = Data("Synthetic reference note one".utf8), noteB = Data("Synthetic reference note two".utf8)
        try insertNote(sql, id: 1, editionID: a, bodyDigest: digestA, editorialID: editor, bytes: noteA)
        #expect(try revision(sql) == initialRevision + 1)
        try insertNote(sql, id: 2, editionID: a, bodyDigest: digestA, editorialID: UUID().uuidString, bytes: noteB)
        #expect(try revision(sql) == initialRevision + 2)
        try sql.run("INSERT INTO versioned_skill_reference_head(edition_id,note_id) VALUES(?,?)", a, 1)
        let selectedRevision = try #require(try revision(sql))
        #expect(selectedRevision == initialRevision + 3)
        try sql.run("UPDATE versioned_skill_reference_head SET note_id=1 WHERE edition_id=?", a)
        #expect(try revision(sql) == selectedRevision)
        #expect(throws: (any Error).self) {
            try insertNote(sql, id: 3, editionID: b, bodyDigest: digestA, editorialID: UUID().uuidString, bytes: noteB)
        }
        #expect(throws: (any Error).self) {
            try insertNote(sql, id: 3, editionID: a, bodyDigest: digestA, editorialID: UUID().uuidString,
                           bytes: Data(repeating: 65, count: 2_049))
        }
        #expect(throws: (any Error).self) {
            try insertNote(sql, id: 3, editionID: a, bodyDigest: digestA, editorialID: UUID().uuidString,
                           bytes: Data([65, 0, 66]))
        }
        #expect(throws: (any Error).self) {
            try sql.run("INSERT INTO versioned_skill_reference_head(edition_id,note_id) VALUES(?,?)", b, 1)
        }
        #expect(throws: (any Error).self) {
            try sql.run("UPDATE versioned_skill_reference_note SET note_utf8=? WHERE note_id=1", Blob(bytes: [65]))
        }
        #expect(throws: (any Error).self) {
            try sql.run("DELETE FROM versioned_skill_reference_note WHERE note_id=1")
        }
        #expect(throws: (any Error).self) {
            try insertNote(sql, id: 3, editionID: a, bodyDigest: digestA, editorialID: editor, bytes: noteB, replace: true)
        }
        #expect(throws: (any Error).self) {
            try sql.run("INSERT OR REPLACE INTO versioned_skill_reference_head(edition_id,note_id) VALUES(?,?)", a, 2)
        }
        #expect(try revision(sql) == selectedRevision)
        #expect(try integer(sql, "SELECT note_id FROM versioned_skill_reference_head") == 1)
        try sql.run("UPDATE versioned_skill_reference_head SET note_id=2 WHERE edition_id=?", a)
        #expect(try revision(sql) == selectedRevision + 1)
        try sql.run("DELETE FROM versioned_skill_reference_head WHERE edition_id=?", a)
        #expect(try revision(sql) == selectedRevision + 2)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_reference_head") == 0)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_reference_note") == 2)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_head") == 2)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_search") == 2)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_verification") == 0)
        let before = sql.totalChanges
        try VersionedSkillReferenceSchema.ensure(on: sql)
        #expect(sql.totalChanges == before)
    }

    @Test("A late note-schema trigger conflict rolls back all new objects without changing v11")
    func atomicNoteSchema() throws {
        let sql = try Connection(.inMemory)
        try VersionedSkillCatalogSchema.ensure(on: sql)
        let before = try revision(sql)
        try sql.execute("""
            CREATE TABLE untouched_note_fixture(value INTEGER);
            INSERT INTO untouched_note_fixture VALUES(42);
            CREATE TRIGGER versioned_skill_reference_head_ai AFTER INSERT ON untouched_note_fixture
                BEGIN SELECT 1; END;
            """)
        #expect(throws: (any Error).self) { try VersionedSkillReferenceSchema.ensure(on: sql) }
        #expect(try integer(sql, "SELECT COUNT(*) FROM sqlite_schema WHERE type='table' AND name LIKE 'versioned_skill_reference_%'") == 0)
        #expect(try integer(sql, "SELECT value FROM untouched_note_fixture") == 42)
        #expect(try revision(sql) == before)
        try VersionedSkillCatalogSchema.verify(on: sql)
        try sql.execute("DROP TRIGGER versioned_skill_reference_head_ai")
        try VersionedSkillReferenceSchema.ensure(on: sql)
        #expect(try revision(sql) == before)
        #expect(try integer(sql, "SELECT COUNT(*) FROM versioned_skill_reference_note") == 0)
    }

    @Test("An incomplete existing note schema cannot be mistaken for an empty verified catalog")
    func incompleteNotes() throws {
        let sql = try Connection(.inMemory)
        try VersionedSkillCatalogSchema.ensure(on: sql)
        try sql.execute("CREATE TABLE versioned_skill_reference_note(unrelated TEXT)")
        #expect(throws: VersionedSkillReferenceSchema.Failure.incompleteExistingReferences) {
            try VersionedSkillReferenceSchema.ensure(on: sql)
        }
        #expect(try integer(sql, "SELECT COUNT(*) FROM sqlite_schema WHERE type='table' AND name LIKE 'versioned_skill_reference_%'") == 1)
        #expect(try revision(sql) == 0)
        try VersionedSkillCatalogSchema.verify(on: sql)
    }

    private func edition(_ guide: String, version: String, body: Data, head: VersionedSkillImportHead) -> VersionedSkillImportEdition {
        .init(guideID: guide, versionLabel: version, sourceOrigin: "local:synthetic-reference-fixture",
              sourceLocator: "fixture/" + guide, sourceRevision: "fixture-revision-" + version,
              licenseID: "TEST", licenseNotice: "Synthetic test permission only", authorDeclared: "Fixture author",
              name: "Synthetic guide " + guide, summary: "Synthetic local reference", category: "fixture",
              tags: ["fixture"], stack: [], declaredRequirements: nil,
              content: .reviewedBody(markdownUTF8: body, expectedSHA256: VersionedSkillCatalogIdentity.digest(body)),
              head: head)
    }

    private func insertNote(_ sql: Connection, id: Int64, editionID: Int64, bodyDigest: String,
                            editorialID: String, bytes: Data, replace: Bool = false) throws {
        let verb = replace ? "INSERT OR REPLACE" : "INSERT"
        try sql.run("""
            \(verb) INTO versioned_skill_reference_note(note_id,edition_id,body_sha256,editorial_id,editorial_source,
                reviewer_declared,reviewed_at,note_sha256,note_utf8) VALUES(?,?,?,?,?,?,?,?,?)
            """, [id, editionID, bodyDigest, editorialID, "synthetic-editorial-source", "Fixture reviewer",
                   stamp, VersionedSkillCatalogIdentity.digest(bytes), Blob(bytes: Array(bytes))])
    }

    private func revision(_ sql: Connection) throws -> Int64? {
        try integer(sql, "SELECT revision FROM versioned_skill_catalog_revision WHERE id=1")
    }

    private func integer(_ sql: Connection, _ query: String) throws -> Int64? {
        try sql.scalar(query) as? Int64
    }
}

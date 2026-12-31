import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Personal skill notes: isolated storage, exact revisions and lazy reads", .serialized)
struct PersonalSkillNoteTests {
    @Test("Personal create, edit and remove survive reopen, preserve reviewed editions, and reject stale selection")
    func durableControls() throws {
        let root = try TestDatabaseScratch.directory("personal-skill-note")
        defer { TestDatabaseScratch.cleanup(root) }
        let db = DatabaseManager(preparingAt: root.appendingPathComponent("catalog.sqlite"))
        defer { db.disconnectForReset() }
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let referenceBytes = Data("An immutable synthetic reference.".utf8)
        let reference = VersionedSkillImportEdition(guideID: "reviewed-fixture", versionLabel: "1",
            sourceOrigin: "synthetic", sourceLocator: "local:fixture", sourceRevision: "rev-1",
            licenseID: "MIT", licenseNotice: "Synthetic fixture used for tests.", name: "Reviewed fixture",
            summary: "Inert reference", category: "local", tags: [], stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: referenceBytes,
                                   expectedSHA256: VersionedSkillCatalogIdentity.digest(referenceBytes)), head: .ifAbsent)
        let imported = try #require(try db.importReviewedSkillEditions([reference], expectedGeneration: generation).first)
        let catalogRevision = try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64
        let initial = try #require(PersonalSkillNoteInput(title: " Titre Café %_ ", text: "Line one\r\nLine two"))
        try db.savePersonalSkillNote(initial, replacing: nil, expectedGeneration: generation)
        let first = try #require(try db.listPersonalSkillNotes(query: "CAFÉ %_", beforeID: nil,
                                                               expectedGeneration: generation).summaries.first)
        #expect(first.title == "Titre Café %_" && first.revision == 1)
        #expect(try db.readPersonalSkillNote(first, expectedGeneration: generation).text.utf8.elementsEqual(initial.text.utf8))
        #expect(try db.listPersonalSkillNotes(query: "Line two", beforeID: nil,
                                             expectedGeneration: generation).summaries.isEmpty)
        let edit = try #require(PersonalSkillNoteInput(title: "Revised title", text: "Changed local text"))
        try db.savePersonalSkillNote(edit, replacing: first, expectedGeneration: generation)
        #expect(throws: PersonalSkillNoteError.staleRecord) {
            try db.savePersonalSkillNote(initial, replacing: first, expectedGeneration: generation)
        }
        #expect(throws: PersonalSkillNoteError.staleRecord) {
            _ = try db.readPersonalSkillNote(first, expectedGeneration: generation)
        }
        #expect(throws: PersonalSkillNoteError.staleRecord) {
            try db.deletePersonalSkillNote(first, expectedGeneration: generation)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        let reopened = try #require(db.startupReadReceipt)
        #expect(generation != reopened)
        #expect(throws: PersonalSkillNoteError.unavailable) {
            _ = try db.listPersonalSkillNotes(query: "", beforeID: nil, expectedGeneration: generation)
        }
        let second = try #require(try db.listPersonalSkillNotes(query: "revised", beforeID: nil,
                                                                expectedGeneration: reopened).summaries.first)
        #expect(first.id == second.id && second.revision == 2)
        #expect(try db.readPersonalSkillNote(second, expectedGeneration: reopened).text == edit.text)
        try db.deletePersonalSkillNote(second, expectedGeneration: reopened)
        db.disconnectForReset()
        db.reopenAfterReset()
        let afterDelete = try #require(db.startupReadReceipt)
        #expect(try db.listPersonalSkillNotes(query: "Revised", beforeID: nil,
                                             expectedGeneration: afterDelete).summaries.isEmpty)
        let prepared = try #require(db.db)
        #expect(try prepared.scalar("SELECT edition_id FROM versioned_skill_head WHERE guide_id='reviewed-fixture'")
                as? Int64 == imported.editionID)
        #expect(try prepared.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1")
                as? Int64 == catalogRevision)
        let stored = try #require(try prepared.scalar("SELECT markdown_utf8 FROM versioned_skill_body") as? Blob)
        #expect(Data(stored.bytes) == referenceBytes)
        try db.savePersonalSkillNote(edit, replacing: nil, expectedGeneration: afterDelete)
        let new = try #require(try db.listPersonalSkillNotes(query: "revised", beforeID: nil,
                                                             expectedGeneration: afterDelete).summaries.first)
        #expect(new.id != second.id && new.revision == 1)
    }

    @Test("v12 to v13 adds only the personal shelf and backs up the intact v12 file")
    func migrateV12() throws {
        let root = try TestDatabaseScratch.directory("personal-skill-note-migration")
        defer { TestDatabaseScratch.cleanup(root) }
        let url = root.appendingPathComponent("from-v12.sqlite")
        let manager = DatabaseManager(preparingAt: url)
        defer { manager.disconnectForReset() }
        let oldGeneration = try #require(manager.startupReadReceipt)
        let original = Data("Reviewed material: keep exact bytes.".utf8)
        let digest = VersionedSkillCatalogIdentity.digest(original)
        let edition = VersionedSkillImportEdition(guideID: "keep-this-reference", versionLabel: "1",
            sourceOrigin: "synthetic", sourceLocator: "local:migration", sourceRevision: "r1",
            licenseID: "MIT", licenseNotice: "Synthetic fixture only.", name: "Migration witness",
            summary: "Inert reference", category: "local", tags: [], stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: original, expectedSHA256: digest), head: .ifAbsent)
        let imported = try #require(try manager.importReviewedSkillEditions([edition],
                                    expectedGeneration: oldGeneration).first)
        try manager.insertProject(id: "fixture", name: "Project", path: "/synthetic-personal-migration")
        try manager.insertSession(id: "chat", projectId: "fixture", title: "Chat", directory: "/synthetic-personal-migration")
        try manager.insertMessage(id: "migrated-message", sessionId: "chat", role: "user", content: "Existing v12 message")
        do {
            let sql = try #require(manager.db)
            try sql.execute("DROP TABLE main.versioned_skill_shelf_hidden")
            try sql.execute("DROP TABLE main.versioned_skill_shelf_state")
            try sql.execute("DROP TABLE main.personal_skill_note")
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>12")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(12,1704067200)")
        }
        manager.disconnectForReset()
        manager.reopenAfterReset()
        let current = try #require(manager.startupReadReceipt)
        #expect(current != oldGeneration)
        let sql = try #require(manager.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
        #expect(try manager.listPersonalSkillNotes(query: "", beforeID: nil,
                                                   expectedGeneration: current).summaries.isEmpty)
        #expect(try sql.scalar("SELECT edition_id FROM versioned_skill_head WHERE guide_id='keep-this-reference'")
                as? Int64 == imported.editionID)
        #expect(try sql.scalar("SELECT content FROM messages WHERE id='migrated-message'") as? String == "Existing v12 message")
        let bytes = try #require(try sql.scalar("SELECT markdown_utf8 FROM versioned_skill_body WHERE body_sha256=?",
                                               digest) as? Blob)
        #expect(Data(bytes.bytes) == original)
        let originalBackup = try Connection(url.appendingPathExtension("pre-v13-backup").path, readonly: true)
        #expect(try originalBackup.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 12)
        #expect(try originalBackup.scalar("SELECT 1 FROM sqlite_schema WHERE name='personal_skill_note'") == nil)
        #expect(try originalBackup.scalar("SELECT content FROM messages WHERE id='migrated-message'")
                as? String == "Existing v12 message")
    }

    @Test("Metadata paging and title matching work when SQLite denies note-body reads and disallows writes")
    func pagingWithoutBody() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        for index in 1...43 {
            let input = try #require(PersonalSkillNoteInput(title: "Test %_ \(index)", text: "Literal body \(index)"))
            try db.savePersonalSkillNote(input, replacing: nil, expectedGeneration: generation)
        }
        #expect(PersonalSkillNoteInput(title: "Bad\0title", text: "Hi") == nil)
        #expect(PersonalSkillNoteInput(title: "No body", text: " ") == nil)
        #expect(PersonalSkillNoteInput(title: "Large", text: String(repeating: "x", count: 32_769)) == nil)
        try sql.execute("PRAGMA query_only=ON")
        let status = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            if action == SQLITE_READ, let table, let column, String(cString: table) == "personal_skill_note",
               String(cString: column) == "body_utf8" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        var ids = [Int64]()
        var before: Int64?
        for expectedSize in [20, 20, 3] {
            let page = try db.listPersonalSkillNotes(query: "TeSt %_", beforeID: before, expectedGeneration: generation)
            #expect(page.summaries.count == expectedSize)
            ids.append(contentsOf: page.summaries.map(\.id))
            before = page.nextBeforeID
        }
        #expect(ids == Array((1...43).reversed()).map(Int64.init))
        #expect(before == nil)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Reset on the same connection cannot reuse a personal edit or delete receipt")
    func resetDoesNotRecycleAuthority() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let input = try #require(PersonalSkillNoteInput(title: "Same title", text: "First personal text"))
        try db.savePersonalSkillNote(input, replacing: nil, expectedGeneration: generation)
        let old = try #require(try db.listPersonalSkillNotes(query: "", beforeID: nil,
                                                             expectedGeneration: generation).summaries.first)
        try db.reset()
        let current = try #require(db.startupReadReceipt)
        #expect(current != generation)
        #expect(throws: PersonalSkillNoteError.unavailable) {
            _ = try db.readPersonalSkillNote(old, expectedGeneration: generation)
        }
        let next = try #require(PersonalSkillNoteInput(title: old.title, text: "Second personal text"))
        try db.savePersonalSkillNote(next, replacing: nil, expectedGeneration: current)
        let fresh = try #require(try db.listPersonalSkillNotes(query: "", beforeID: nil,
                                                               expectedGeneration: current).summaries.first)
        #expect(old.id == fresh.id && old.revision == fresh.revision && old.title == fresh.title)
        #expect(old.stableID != fresh.stableID)
        #expect(throws: PersonalSkillNoteError.staleRecord) {
            _ = try db.readPersonalSkillNote(old, expectedGeneration: current)
        }
        #expect(throws: PersonalSkillNoteError.staleRecord) {
            try db.savePersonalSkillNote(input, replacing: old, expectedGeneration: current)
        }
        #expect(throws: PersonalSkillNoteError.staleRecord) {
            try db.deletePersonalSkillNote(old, expectedGeneration: current)
        }
        #expect(try db.readPersonalSkillNote(fresh, expectedGeneration: current).text == next.text)
    }

    @Test("Explicit reviewed copy keeps exact origin while personal edits never affect the reviewed edition")
    func copySourceStaysImmutable() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let editionText = "A synthetic local reference.\r\nKeep original bytes."
        let bytes = Data(editionText.utf8)
        let digest = VersionedSkillCatalogIdentity.digest(bytes)
        let new = VersionedSkillImportEdition(guideID: "copied-reference", versionLabel: "1",
            sourceOrigin: "synthetic", sourceLocator: "local:copy", sourceRevision: "r1",
            licenseID: "MIT", licenseNotice: "Exact fixture notice.", authorDeclared: "Fixture editor", name: "Reference",
            summary: "Inert reference", category: "local", tags: [], stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: digest), head: .ifAbsent)
        let imported = try #require(try db.importReviewedSkillEditions([new], expectedGeneration: generation).first)
        let shown = try #require(try db.readVersionedSkillEditionBody(guideID: new.guideID,
            editionID: imported.editionID, expectedDigest: digest, expectedGeneration: generation))
        try db.saveExplicitPersonalSkillCopy(shown)
        let first = try #require(try db.listPersonalSkillNotes(query: "", beforeID: nil,
                                                              expectedGeneration: generation).summaries.first)
        let stored = try db.readPersonalSkillNote(first, expectedGeneration: generation)
        let origin = try #require(stored.origin)
        #expect(stored.text.utf8.elementsEqual(editionText.utf8))
        #expect(origin.guideID == new.guideID && origin.editionID == imported.editionID)
        #expect(origin.originalSHA256 == digest && origin.sourceRevision == "r1")
        #expect(origin.licenseNotice == new.licenseNotice && origin.authorDeclared == "Fixture editor")
        let edit = try #require(PersonalSkillNoteInput(title: "My wording", text: "An edited personal copy."))
        try db.savePersonalSkillNote(edit, replacing: first, expectedGeneration: generation)
        let latest = try #require(try db.listPersonalSkillNotes(query: "My wording", beforeID: nil,
                                                               expectedGeneration: generation).summaries.first)
        let modified = try db.readPersonalSkillNote(latest, expectedGeneration: generation)
        #expect(modified.origin?.originalSHA256 == digest && modified.origin?.licenseNotice == new.licenseNotice)
        #expect(modified.text == edit.text)
        #expect(throws: (any Error).self) {
            try sql.run("UPDATE main.personal_skill_note SET copy_origin=NULL WHERE note_id=?", latest.id)
        }
        #expect(try db.readVersionedSkillEditionBody(guideID: new.guideID, editionID: imported.editionID,
            expectedDigest: digest, expectedGeneration: generation)?.markdown.utf8.elementsEqual(editionText.utf8) == true)
        #expect(try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation) == shown.catalogRevision)
        let another = VersionedSkillImportEdition(guideID: "different-guide", versionLabel: "1",
            sourceOrigin: "synthetic", sourceLocator: "local:another", sourceRevision: "r1",
            licenseID: nil, licenseNotice: nil, name: "Other", summary: "Inert metadata",
            category: "local", tags: [], stack: nil, declaredRequirements: nil, content: .referenceOnly, head: .ifAbsent)
        _ = try db.importReviewedSkillEditions([another], expectedGeneration: generation)
        #expect(throws: PersonalSkillNoteError.staleRecord) { try db.saveExplicitPersonalSkillCopy(shown) }
        #expect(try db.listPersonalSkillNotes(query: "", beforeID: nil, expectedGeneration: generation).summaries.count == 1)
    }
    @Test("Copied Kotlin source retains exact complete bundled LICENSE and NOTICE receipts after reopen")
    func exactApacheOrigin() throws {
        let root = try TestDatabaseScratch.directory("personal-copy-apache")
        defer { TestDatabaseScratch.cleanup(root) }
        let db = DatabaseManager(preparingAt: root.appendingPathComponent("apache.sqlite"))
        defer { db.disconnectForReset() }
        let generation = try #require(db.startupReadReceipt)
        let proposals = try VersionedReviewedReferencePack.bundledEditions(packID: "reviewed-reference-pack-034")
        let proposal = try #require(proposals.first { $0.sourceOrigin == "github:Kotlin/kotlinx.coroutines" })
        guard case let .reviewedBody(bytes, digest) = proposal.content else {
            Issue.record("Pinned Kotlin fixture did not include reviewed body bytes")
            return
        }
        let inserted = try #require(try db.importReviewedSkillEditions([proposal], expectedGeneration: generation).first)
        let selected = try #require(try db.readVersionedSkillEditionBody(guideID: proposal.guideID,
            editionID: inserted.editionID, expectedDigest: digest, expectedGeneration: generation))
        let expected = try VersionedReviewedReferencePack.bundledLegalArtifacts(for: selected)
        #expect(Set(expected.map { $0.descriptor.kind.rawValue }) == ["license", "notice"])
        try db.saveExplicitPersonalSkillCopy(selected)
        db.disconnectForReset()
        db.reopenAfterReset()
        let current = try #require(db.startupReadReceipt)
        let row = try #require(try db.listPersonalSkillNotes(query: "", beforeID: nil,
                                                             expectedGeneration: current).summaries.first)
        let copy = try db.readPersonalSkillNote(row, expectedGeneration: current)
        let origin = try #require(copy.origin)
        #expect(Data(copy.text.utf8) == bytes && origin.originalSHA256 == digest)
        #expect(origin.legalArtifacts.count == expected.count)
        for (stored, exact) in zip(origin.legalArtifacts, expected) {
            let source = exact.descriptor
            #expect(stored.id == source.id && stored.kind == source.kind.rawValue && stored.licenseID == source.licenseID)
            #expect(stored.sourceRepo == source.sourceRepo && stored.sourceCommit == source.sourceCommit)
            #expect(stored.sourcePath == source.sourcePath && stored.sourceBlob == source.sourceBlob)
            #expect(stored.sha256 == source.sha256 && stored.byteCount == source.byteCount)
            #expect(Data(stored.text.utf8) == exact.utf8)
        }
    }

}

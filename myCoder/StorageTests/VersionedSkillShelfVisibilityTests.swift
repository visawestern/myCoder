import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Reversible library-only reference visibility", .serialized)
struct VersionedSkillShelfVisibilityTests {
    @Test("Visibility before LIMIT applies to both keyset and ranked metadata, without touching saved guides")
    func boundedAndReversible() throws {
        let scratch = try TestDatabaseScratch.directory("shelf-visibility")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager(preparingAt: scratch.appendingPathComponent("catalog.sqlite"))
        defer { db.disconnectForReset() }
        let generation = try #require(db.startupReadReceipt)
        let a = try add(db, generation, guide: "synthetic-a")
        let b = try add(db, generation, guide: "synthetic-b")
        let c = try add(db, generation, guide: "synthetic-c")
        let visible = try query(.visible, limit: 1)
        let ranked = try query(.visible, text: "synthetic", limit: 1)
        let all = try query(.all, limit: 4)
        let defaultQuery = try #require(VersionedSkillSearchQuery(text: "synthetic"))
        let start = try #require(try db.searchVersionedSkills(visible, expectedGeneration: generation))
        let hit = try #require(start.hits.first)
        #expect(hit.editionID == c.editionID)
        let cursor = try #require(start.nextCursor)
        let firstRanked = try #require(try db.searchVersionedSkills(ranked, expectedGeneration: generation))
        let rankedCursor = try #require(firstRanked.nextCursor)
        let initialAll = try db.searchVersionedSkills(all, expectedGeneration: generation)
        let initialDefault = try db.searchVersionedSkills(defaultQuery, expectedGeneration: generation)
        let noteText = try #require(PersonalSkillNoteInput(title: "Private note", text: "Separate text"))
        try db.savePersonalSkillNote(noteText, replacing: nil, expectedGeneration: generation)

        let sql = try #require(db.db)
        try #require(sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            if action == SQLITE_READ, let table, let column,
               String(cString: table) == "versioned_skill_body", String(cString: column) == "markdown_utf8" {
                return SQLITE_DENY
            }
            return SQLITE_OK
        }, nil) == SQLITE_OK)
        try db.setVersionedSkillHiddenInShelf(true, selected: hit, page: start)
        #expect(try db.searchVersionedSkills(visible, cursor: cursor, expectedGeneration: generation) == nil)
        #expect(try db.searchVersionedSkills(ranked, cursor: rankedCursor, expectedGeneration: generation) == nil)
        #expect(throws: VersionedSkillShelfError.staleSelection) {
            try db.setVersionedSkillHiddenInShelf(true, selected: hit, page: start)
        }
        let after = try #require(try db.searchVersionedSkills(visible, expectedGeneration: generation))
        #expect(after.hits.map(\.editionID) == [b.editionID])
        #expect(!after.hasMatchingShelfSnapshot(start))
        let next = try #require(after.nextCursor)
        #expect(try db.searchVersionedSkills(visible, cursor: next, expectedGeneration: generation)?
            .hits.map(\.editionID) == [a.editionID])
        let hidden = try query(.hidden, text: "synthetic", limit: 1)
        let hiddenPage = try #require(try db.searchVersionedSkills(hidden, expectedGeneration: generation))
        #expect(hiddenPage.hits.map(\.editionID) == [c.editionID] && !hiddenPage.hasMore)
        #expect(initialAll == (try db.searchVersionedSkills(all, expectedGeneration: generation)))
        #expect(initialDefault == (try db.searchVersionedSkills(defaultQuery, expectedGeneration: generation)))
        #expect(try db.listPersonalSkillNotes(query: "Private", beforeID: nil,
                                               expectedGeneration: generation).summaries.count == 1)
        try #require(sqlite3_set_authorizer(sql.handle, nil, nil) == SQLITE_OK)

        db.disconnectForReset()
        db.reopenAfterReset()
        let reopened = try #require(db.startupReadReceipt)
        #expect(reopened != generation)
        #expect(throws: VersionedSkillShelfError.unavailable) {
            try db.setVersionedSkillHiddenInShelf(false, selected: hit, page: hiddenPage)
        }
        let saved = try #require(try db.searchVersionedSkills(hidden, expectedGeneration: reopened))
        let savedHit = try #require(saved.hits.first)
        #expect(savedHit.editionID == c.editionID)
        try db.setVersionedSkillHiddenInShelf(false, selected: savedHit, page: saved)
        #expect(try db.searchVersionedSkills(hidden, expectedGeneration: reopened)?.hits == [])
        let restored = try #require(try db.searchVersionedSkills(visible, expectedGeneration: reopened))
        #expect(restored.hits.map(\.editionID) == [c.editionID] && restored.catalogRevision == start.catalogRevision)
        let digest = try #require(hit.bodySHA256)
        let body = try #require(try db.readVersionedSkillEditionBody(guideID: hit.guideID,
            editionID: hit.editionID, expectedDigest: digest, expectedGeneration: reopened))
        #expect(body.markdown == "Synthetic reference text: synthetic-c v1")
    }

    @Test("Same database reset and exact replacement reject stale receipt even after row IDs are reused")
    func resetAndReplacement() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let a = try add(db, generation, guide: "same")
        let visible = try query(.visible)
        let start = try #require(try db.searchVersionedSkills(visible, expectedGeneration: generation))
        let hit = try #require(start.hits.first)
        try db.setVersionedSkillHiddenInShelf(true, selected: hit, page: start)
        let hidden = try query(.hidden)
        let beforeReplacement = try #require(try db.searchVersionedSkills(hidden, expectedGeneration: generation))
        let older = try #require(beforeReplacement.hits.first)
        let replacement = try add(db, generation, guide: "same", version: "v2",
                                  head: .replace(expectedEditionID: a.editionID))
        #expect(throws: VersionedSkillShelfError.staleSelection) {
            try db.setVersionedSkillHiddenInShelf(false, selected: older, page: beforeReplacement)
        }
        let afterReplacement = try #require(try db.searchVersionedSkills(hidden, expectedGeneration: generation))
        let changed = try #require(afterReplacement.hits.first)
        #expect(changed.editionID == replacement.editionID)
        try db.setVersionedSkillHiddenInShelf(false, selected: changed, page: afterReplacement)
        let history = try #require(try db.listVersionedSkillEditions(guideID: "same", expectedGeneration: generation))
        #expect(history.editions.map(\.editionID) == [replacement.editionID, a.editionID])

        try db.reset() // synthetic in-memory-only fixture
        let resetGeneration = try #require(db.startupReadReceipt)
        _ = try add(db, resetGeneration, guide: "same")
        let replayed = try #require(try db.searchVersionedSkills(visible, expectedGeneration: resetGeneration))
        #expect(replayed.hits.first?.editionID == hit.editionID)
        #expect(!replayed.hasMatchingShelfSnapshot(start))
        #expect(throws: (any Error).self) {
            try db.setVersionedSkillHiddenInShelf(true, selected: hit, page: start)
        }
        #expect(try db.searchVersionedSkills(hidden, expectedGeneration: resetGeneration)?.hits == [])
    }

    @Test("Shelf changes use the exact binary logical identity, not canonical Unicode equality")
    func exactGuideIdentity() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let first = try add(db, generation, guide: "Synthetic-é")
        let second = try add(db, generation, guide: "Synthetic-e\u{301}")
        let query = try query(.visible)
        let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        let hit = try #require(page.hits.first { $0.editionID == first.editionID })
        try db.setVersionedSkillHiddenInShelf(true, selected: hit, page: page)
        #expect(try db.searchVersionedSkills(query, expectedGeneration: generation)?
            .hits.map(\.editionID) == [second.editionID])
        let hidden = try #require(try db.searchVersionedSkills(try self.query(.hidden), expectedGeneration: generation))
        let sql = try #require(db.db)
        let hiddenBytes = try #require(try sql.scalar("SELECT CAST(guide_id AS BLOB) FROM versioned_skill_shelf_hidden") as? Blob)
        #expect(hiddenBytes.bytes.elementsEqual(hit.guideID.utf8))
        #expect(hidden.hits.map(\.editionID) == [first.editionID])
    }

    @Test("v13 to v14 preserves personal notes and reviewed records in the actual pre-v14 backup")
    func migrateV13() throws {
        let scratch = try TestDatabaseScratch.directory("shelf-migrate")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("from-v13.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let oldGeneration = try #require(db.startupReadReceipt)
        let imported = try add(db, oldGeneration, guide: "migrate")
        let note = try #require(PersonalSkillNoteInput(title: "Existing v13 note", text: "Exact personal content"))
        try db.savePersonalSkillNote(note, replacing: nil, expectedGeneration: oldGeneration)
        let sql = try #require(db.db)
        try sql.execute("DROP TABLE main.versioned_skill_shelf_hidden")
        try sql.execute("DROP TABLE main.versioned_skill_shelf_state")
        try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
        try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
        try sql.run("DELETE FROM schema_version WHERE version>13")
        try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(13,1704067200)")
        db.disconnectForReset()
        db.reopenAfterReset()
        let generation = try #require(db.startupReadReceipt)
        let shown = try #require(try db.searchVersionedSkills(try query(.visible), expectedGeneration: generation))
        #expect(shown.hits.map(\.editionID) == [imported.editionID])
        let saved = try #require(try db.listPersonalSkillNotes(query: "Existing", beforeID: nil,
                                                              expectedGeneration: generation).summaries.first)
        #expect(try db.readPersonalSkillNote(saved, expectedGeneration: generation).text == note.text)
        let backup = try Connection(url.appendingPathExtension("pre-v14-backup").path, readonly: true)
        #expect(try backup.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 13)
        #expect(try backup.scalar("SELECT title FROM personal_skill_note") as? String == note.title)
        #expect(try backup.scalar("SELECT edition_id FROM versioned_skill_head") as? Int64 == imported.editionID)
        #expect(try backup.scalar("SELECT name FROM sqlite_schema WHERE name='versioned_skill_shelf_state'") == nil)
    }

    private func query(_ scope: VersionedSkillSearchQuery.ShelfVisibility, text: String = "", limit: Int = 20) throws
        -> VersionedSkillSearchQuery {
        try #require(VersionedSkillSearchQuery(text: text, shelfVisibility: scope, limit: limit))
    }

    private func add(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt, guide: String,
                     version: String = "v1", head: VersionedSkillImportHead = .ifAbsent) throws -> VersionedSkillImportReceipt {
        let body = Data("Synthetic reference text: \(guide) \(version)".utf8)
        let entry = VersionedSkillImportEdition(guideID: guide, versionLabel: version,
            sourceOrigin: "synthetic", sourceLocator: "local:" + guide, sourceRevision: "rev-" + version,
            licenseID: "MIT", licenseNotice: "Synthetic fixture only", name: "Synthetic reference",
            summary: "Inert reference", category: "synthetic", tags: [], stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: body, expectedSHA256: VersionedSkillCatalogIdentity.digest(body)), head: head)
        return try #require(try db.importReviewedSkillEditions([entry], expectedGeneration: generation).first)
    }
}

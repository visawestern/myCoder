import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage

@Suite("Explicit literal local draft reference admission", .serialized)
struct VersionedSkillManualDraftReferenceTests {
    @Test("One explicit historical edition retains exact text and metadata; preparation is query-only")
    func historicalPreview() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let guide = "synthetic-history"
        let old = try add(db, generation, guide: guide, version: "v1", body: "Literal original é\n")
        let current = try add(db, generation, guide: guide, version: "v2", body: "Distinct current text",
                              head: .replace(expectedEditionID: old.editionID))
        let page = try self.page(db, generation, .visible)
        #expect(page.hits.map(\.editionID) == [current.editionID])
        let shown = try body(db, generation, old, guideID: guide)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        let accepted = try #require(try db.prepareVersionedSkillManualDraftReference(shown, page: page))
        #expect(accepted.edition.editionID == old.editionID && !accepted.edition.isCurrent)
        #expect(accepted.edition.versionLabel == "v1" && accepted.edition.sourceRevision == "rev-v1")
        #expect(accepted.edition.authorDeclared == "Synthetic author")
        #expect(accepted.bodySHA256 == shown.bodySHA256 && accepted.markdown.utf8.elementsEqual(shown.markdown.utf8))
        #expect(accepted.licenseNotice == "Synthetic notice")
        #expect(try db.isVersionedSkillManualDraftReferenceCurrent(accepted))
        #expect(sql.totalChanges == writes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Hide revokes prior draft receipt and denies even opening stale preview bytes; restore requires fresh page")
    func hiddenAndRestored() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let imported = try add(db, generation, guide: "synthetic-hide", version: "v1", body: "Local reference")
        let shown = try body(db, generation, imported, guideID: "synthetic-hide")
        let visible = try page(db, generation, .visible)
        let first = try #require(visible.hits.first)
        let accepted = try #require(try db.prepareVersionedSkillManualDraftReference(shown, page: visible))
        try db.setVersionedSkillHiddenInShelf(true, selected: first, page: visible)
        let sql = try #require(db.db)
        let status = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            if action == SQLITE_READ, let table, let column, String(cString: table) == "versioned_skill_body",
                String(cString: column) == "markdown_utf8" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        #expect(try db.prepareVersionedSkillManualDraftReference(shown, page: visible) == nil)
        #expect(try !db.isVersionedSkillManualDraftReferenceCurrent(accepted))
        let hidden = try page(db, generation, .hidden)
        #expect(try db.prepareVersionedSkillManualDraftReference(shown, page: hidden) == nil)
        try #require(sqlite3_set_authorizer(sql.handle, nil, nil) == SQLITE_OK)
        let selected = try #require(hidden.hits.first)
        try db.setVersionedSkillHiddenInShelf(false, selected: selected, page: hidden)
        #expect(try db.prepareVersionedSkillManualDraftReference(shown, page: visible) == nil)
        #expect(try !db.isVersionedSkillManualDraftReferenceCurrent(accepted))
        let fresh = try page(db, generation, .visible)
        let restored = try #require(try db.prepareVersionedSkillManualDraftReference(shown, page: fresh))
        #expect(try db.isVersionedSkillManualDraftReferenceCurrent(restored))
    }

    @Test("Foreign guide, catalog changes and same-connection reset cannot admit old draft receipts")
    func staleCatalogAndGeneration() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let imported = try add(db, generation, guide: "synthetic-reset", version: "v1", body: "Original")
        let shown = try body(db, generation, imported, guideID: "synthetic-reset")
        let originalPage = try page(db, generation, .visible)
        let accepted = try #require(try db.prepareVersionedSkillManualDraftReference(shown, page: originalPage))
        let other = try add(db, generation, guide: "synthetic-other", version: "v1", body: "Other body")
        let newerPage = try page(db, generation, .visible)
        let otherBody = try body(db, generation, other, guideID: "synthetic-other")
        #expect(try db.prepareVersionedSkillManualDraftReference(otherBody, page: originalPage) == nil)
        #expect(try db.prepareVersionedSkillManualDraftReference(shown, page: newerPage) == nil)
        let freshOriginal = try body(db, generation, imported, guideID: "synthetic-reset")
        let narrowedQuery = try #require(VersionedSkillSearchQuery(text: "", shelfVisibility: .visible, limit: 1))
        let narrowedPage = try #require(try db.searchVersionedSkills(narrowedQuery, expectedGeneration: generation))
        #expect(narrowedPage.hits.map(\.editionID) == [other.editionID])
        #expect(try db.prepareVersionedSkillManualDraftReference(freshOriginal, page: narrowedPage) == nil)
        #expect(try !db.isVersionedSkillManualDraftReferenceCurrent(accepted))
        try db.reset() // isolated synthetic in-memory database only
        let currentGeneration = try #require(db.startupReadReceipt)
        _ = try add(db, currentGeneration, guide: "synthetic-reset", version: "v1", body: "Original")
        #expect(try !db.isVersionedSkillManualDraftReferenceCurrent(accepted))
        #expect(try db.prepareVersionedSkillManualDraftReference(shown, page: originalPage) == nil)
        let foreign = DatabaseManager.createInMemory()
        let fg = try #require(foreign.startupReadReceipt)
        _ = try add(foreign, fg, guide: "synthetic-reset", version: "v1", body: "Original")
        #expect(try !foreign.isVersionedSkillManualDraftReferenceCurrent(accepted))
    }

    @Test("An oversized but valid stored edition cannot be silently truncated into a draft reference")
    func bodyBound() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let imported = try add(db, generation, guide: "synthetic-oversize", version: "v1",
                               body: String(repeating: "a", count: 32_769))
        let shown = try body(db, generation, imported, guideID: "synthetic-oversize")
        #expect(shown.markdown.utf8.count == 32_769)
        let visible = try page(db, generation, .visible)
        #expect(try db.prepareVersionedSkillManualDraftReference(shown, page: visible) == nil)
    }

    private func page(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                      _ scope: VersionedSkillSearchQuery.ShelfVisibility) throws -> VersionedSkillSearchPage {
        let query = try #require(VersionedSkillSearchQuery(text: "", shelfVisibility: scope))
        return try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
    }

    private func body(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                      _ item: VersionedSkillImportReceipt, guideID: String) throws -> VersionedSkillEditionBody {
        let sql = try #require(db.db)
        let digest = try #require(try sql.scalar("SELECT body_sha256 FROM versioned_skill_edition WHERE edition_id=?",
                                                item.editionID) as? String)
        return try #require(try db.readVersionedSkillEditionBody(guideID: guideID, editionID: item.editionID,
            expectedDigest: digest, expectedGeneration: generation))
    }

    private func add(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt, guide: String,
                     version: String, body: String, head: VersionedSkillImportHead = .ifAbsent) throws
        -> VersionedSkillImportReceipt {
        let bytes = Data(body.utf8)
        let entry = VersionedSkillImportEdition(guideID: guide, versionLabel: version,
            sourceOrigin: "synthetic", sourceLocator: "local:" + guide, sourceRevision: "rev-" + version,
            licenseID: "MIT", licenseNotice: "Synthetic notice", authorDeclared: "Synthetic author",
            name: "Synthetic reference", summary: "Inert metadata", category: "synthetic", tags: [],
            stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: VersionedSkillCatalogIdentity.digest(bytes)),
            head: head)
        return try #require(try db.importReviewedSkillEditions([entry], expectedGeneration: generation).first)
    }
}

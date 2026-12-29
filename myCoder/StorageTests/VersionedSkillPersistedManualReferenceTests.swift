import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Persisted manual reference selection", .serialized)
struct VersionedSkillPersistedManualReferenceTests {
    @Test("Fresh manager preserves personal edit and excludes hidden guide from literal draft admission until explicit restore")
    func persistedShelfAdmission() throws {
        let scratch = try TestDatabaseScratch.directory("persisted-manual-reference")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("catalog.sqlite")
        let initial = DatabaseManager(preparingAt: url)
        defer { initial.disconnectForReset() }
        let firstGeneration = try #require(initial.startupReadReceipt)
        let guide = "synthetic-hidden"
        let oldText = "Literal reviewed edition e\u{301}\r\nKeep exact bytes."
        let old = try add(initial, firstGeneration, guide: guide, version: "v1", text: oldText)
        let current = try add(initial, firstGeneration, guide: guide, version: "v2", text: "New reviewed edition",
                              head: .replace(expectedEditionID: old.editionID))
        let control = try add(initial, firstGeneration, guide: "synthetic-control", version: "v1", text: "Control text")
        let rankedVisible = try query(.visible)
        let rankedHidden = try query(.hidden)
        let rankedAll = try query(.all)
        let visible = try page(initial, firstGeneration, rankedVisible)
        let allBefore = try page(initial, firstGeneration, rankedAll)
        let selected = try #require(visible.hits.first { $0.editionID == current.editionID })
        let oldDigest = VersionedSkillCatalogIdentity.digest(Data(oldText.utf8))
        let original = try body(initial, firstGeneration, guide: guide, editionID: old.editionID, digest: oldDigest)
        let prepared = try initial.prepareVersionedSkillManualDraftReference(original, page: visible)
        let oldReceipt = try #require(prepared)
        #expect(oldReceipt.edition.editionID == old.editionID && !oldReceipt.edition.isCurrent)

        // A personal copy is independent of reviewed history and shelf visibility.
        try initial.saveExplicitPersonalSkillCopy(original)
        let originalNotes = try initial.listPersonalSkillNotes(query: "Synthetic", beforeID: nil,
                                                                expectedGeneration: firstGeneration)
        let originalCopy = try #require(originalNotes.summaries.first)
        let edit = try #require(PersonalSkillNoteInput(title: "My personal edit", text: "Only my wording"))
        try initial.savePersonalSkillNote(edit, replacing: originalCopy, expectedGeneration: firstGeneration)
        try initial.insertSession(id: "synthetic-draft", projectId: scratch.path, title: "Local draft", directory: scratch.path)
        try initial.setSessionDraft(sessionId: "synthetic-draft", text: "User text", attachmentsJSON: "User attachments")
        try initial.setVersionedSkillHiddenInShelf(true, selected: selected, page: visible)
        let hiddenBeforeRestart = try page(initial, firstGeneration, rankedHidden)
        #expect(hiddenBeforeRestart.hits.map(\.editionID) == [current.editionID])
        #expect(try page(initial, firstGeneration, rankedVisible).hits.map(\.editionID) == [control.editionID])
        initial.disconnectForReset()

        // New manager instance, not a cached in-memory browser result or the same connection.
        let reopened = DatabaseManager(preparingAt: url)
        defer { reopened.disconnectForReset() }
        let generation = try #require(reopened.startupReadReceipt)
        #expect(generation != firstGeneration)
        let visibleAfter = try page(reopened, generation, rankedVisible)
        let hiddenAfter = try page(reopened, generation, rankedHidden)
        let allAfter = try page(reopened, generation, rankedAll)
        #expect(visibleAfter.hits.map(\.editionID) == [control.editionID])
        #expect(hiddenAfter.hits == hiddenBeforeRestart.hits)
        #expect(allAfter.hits == allBefore.hits && allAfter.catalogRevision == allBefore.catalogRevision)
        let reopenedNotes = try reopened.listPersonalSkillNotes(query: "PERSONAL EDIT", beforeID: nil,
                                                                  expectedGeneration: generation)
        let reopenedCopy = try #require(reopenedNotes.summaries.first)
        let copied = try reopened.readPersonalSkillNote(reopenedCopy, expectedGeneration: generation)
        #expect(reopenedCopy.stableID == originalCopy.stableID && reopenedCopy.revision == 2)
        #expect(copied.text == edit.text)
        #expect(copied.origin?.originalSHA256 == oldDigest && copied.origin?.editionID == old.editionID)
        #expect(copied.origin?.sourceRevision == "rev-v1" && copied.origin?.licenseNotice == "Synthetic notice")
        let hiddenPreview = try body(reopened, generation, guide: guide, editionID: old.editionID, digest: oldDigest)
        do {
            let sql = try #require(reopened.db)
            // Denial is before opening any reference body; metadata query still works.
            let authorizer = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
                if action == SQLITE_READ, let table, let column, String(cString: table) == "versioned_skill_body",
                   String(cString: column) == "markdown_utf8" { return SQLITE_DENY }
                return SQLITE_OK
            }, nil)
            try #require(authorizer == SQLITE_OK)
            defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
            try sql.execute("PRAGMA query_only=ON")
            let writes = sql.totalChanges
            #expect(try !reopened.isVersionedSkillManualDraftReferenceCurrent(oldReceipt))
            #expect(try reopened.prepareVersionedSkillManualDraftReference(original, page: visible) == nil)
            #expect(try reopened.prepareVersionedSkillManualDraftReference(hiddenPreview, page: hiddenAfter) == nil)
            #expect(try reopened.prepareVersionedSkillManualDraftReference(hiddenPreview, page: visibleAfter) == nil)
            #expect(sql.totalChanges == writes)
            try sql.execute("PRAGMA query_only=OFF")
            let removedAuthorizer = sqlite3_set_authorizer(sql.handle, nil, nil)
            try #require(removedAuthorizer == SQLITE_OK)

        }

        let restoreChoice = try #require(hiddenAfter.hits.first)
        try reopened.setVersionedSkillHiddenInShelf(false, selected: restoreChoice, page: hiddenAfter)
        let freshVisible = try page(reopened, generation, rankedVisible)
        #expect(freshVisible.hits == visible.hits)
        #expect(try page(reopened, generation, rankedHidden).hits.isEmpty)
        #expect(try !reopened.isVersionedSkillManualDraftReferenceCurrent(oldReceipt))
        #expect(try reopened.prepareVersionedSkillManualDraftReference(hiddenPreview, page: visibleAfter) == nil)
        let freshPreview = try body(reopened, generation, guide: guide, editionID: old.editionID, digest: oldDigest)
        let freshReceipt = try reopened.prepareVersionedSkillManualDraftReference(freshPreview, page: freshVisible)
        let admitted = try #require(freshReceipt)
        #expect(admitted.markdown.utf8.elementsEqual(oldText.utf8))
        #expect(admitted.edition.editionID == old.editionID && admitted.bodySHA256 == oldDigest)
        #expect(admitted.licenseNotice == "Synthetic notice" && admitted.edition.authorDeclared == "Synthetic author")
        #expect(try reopened.isVersionedSkillManualDraftReferenceCurrent(admitted))
        let untouched = try reopened.getSessionDraft(sessionId: "synthetic-draft")
        #expect(untouched.text == "User text" && untouched.attachmentsJSON == "User attachments")
        // Admission returns a literal reference; it never writes the draft or dispatches a request.
        do {
            let currentSQL = try #require(reopened.db)
            #expect(try currentSQL.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        }
        reopened.disconnectForReset()

        let restoredAgain = DatabaseManager(preparingAt: url)
        defer { restoredAgain.disconnectForReset() }
        let finalGeneration = try #require(restoredAgain.startupReadReceipt)
        #expect(finalGeneration != generation)
        let afterRestoreRestart = try page(restoredAgain, finalGeneration, rankedVisible)
        #expect(afterRestoreRestart.hits == visible.hits)
        #expect(try page(restoredAgain, finalGeneration, rankedHidden).hits.isEmpty)
        #expect(try !restoredAgain.isVersionedSkillManualDraftReferenceCurrent(admitted))
        let finalNotes = try restoredAgain.listPersonalSkillNotes(query: "Personal edit", beforeID: nil,
                                                                   expectedGeneration: finalGeneration)
        let finalNote = try #require(finalNotes.summaries.first)
        #expect(finalNote == reopenedCopy)
    }

    private func query(_ scope: VersionedSkillSearchQuery.ShelfVisibility) throws -> VersionedSkillSearchQuery {
        try #require(VersionedSkillSearchQuery(text: "synthetic", shelfVisibility: scope, limit: 8))
    }

    private func page(_ manager: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                      _ query: VersionedSkillSearchQuery) throws -> VersionedSkillSearchPage {
        let found = try manager.searchVersionedSkills(query, expectedGeneration: generation)
        return try #require(found)
    }

    private func body(_ manager: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                      guide: String, editionID: Int64, digest: String) throws -> VersionedSkillEditionBody {
        let found = try manager.readVersionedSkillEditionBody(guideID: guide, editionID: editionID,
            expectedDigest: digest, expectedGeneration: generation)
        return try #require(found)
    }

    private func add(_ manager: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                     guide: String, version: String, text: String,
                     head: VersionedSkillImportHead = .ifAbsent) throws -> VersionedSkillImportReceipt {
        let bytes = Data(text.utf8)
        let entry = VersionedSkillImportEdition(guideID: guide, versionLabel: version,
            sourceOrigin: "synthetic", sourceLocator: "local:" + guide, sourceRevision: "rev-" + version,
            licenseID: "MIT", licenseNotice: "Synthetic notice", authorDeclared: "Synthetic author",
            name: "Synthetic reference", summary: "Inert metadata", category: "synthetic", tags: [],
            stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: VersionedSkillCatalogIdentity.digest(bytes)), head: head)
        let imported = try manager.importReviewedSkillEditions([entry], expectedGeneration: generation)
        return try #require(imported.first)
    }
}

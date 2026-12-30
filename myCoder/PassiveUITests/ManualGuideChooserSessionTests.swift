import Foundation
import class SQLite.Connection
import SQLite3
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Read-only composer guide chooser", .serialized, .timeLimit(.minutes(1)))
struct ManualGuideChooserSessionTests {
    @Test("Actual standalone chooser denies hidden/mutation controls and stale preview, prepares only literal selected text")
    func exactStandaloneSelection() async throws {
        let fixture = try makeFixture()
        let chooser = fixture.chooser, browser = chooser.browser
        browser.search()
        try await wait { browser.pageStatus == .ready }
        let page = try #require(browser.page)
        let hit = try #require(page.hits.first)
        let revision = browser.pageRevision
        browser.selectShelf(.hidden)
        browser.setShelfHidden(true, editionID: hit.editionID, presented: revision)
        browser.toggleComparison(hit.editionID, presented: revision)
        #expect(browser.draft.shelfVisibility == .visible && browser.pageRevision == revision)
        #expect(browser.comparisonIDs.isEmpty && !browser.shelfUpdating)
        browser.togglePreview(hit.editionID, inHistory: false, presented: revision)
        try await wait { browser.manualPreview != nil }
        let old = try #require(browser.manualPreview)
        browser.togglePreview(hit.editionID, inHistory: false, presented: revision)
        #expect(browser.manualPreview == nil)
        browser.togglePreview(hit.editionID, inHistory: false, presented: revision)
        try await wait { browser.manualPreview != nil }
        let current = try #require(browser.manualPreview)
        #expect(current.id != old.id)
        chooser.prepare(old, currentOwner: { fixture.owner })
        #expect(!chooser.preparing && chooser.preparedText == nil)
        chooser.prepare(current, currentOwner: { fixture.owner })
        try await wait { !chooser.preparing }
        let prepared = try #require(chooser.displayedPreparedText(currentOwner: fixture.owner))
        #expect(chooser.displayedPreparedText(currentOwner: nil) == nil)
        #expect(prepared.contains("Source revision: synthetic-r1") && prepared.contains("Synthetic notice"))
        #expect(prepared.utf8.suffix(fixture.text.utf8.count).elementsEqual(fixture.text.utf8))
        let stored = try fixture.db.getSessionDraft(sessionId: "chat")
        #expect(stored.text == "User's own draft" && stored.attachmentsJSON == "User attachments")
        #expect(fixture.changes == fixture.sql.totalChanges && chooser.unavailable == false)
        browser.togglePreview(hit.editionID, inHistory: false, presented: revision)
        #expect(chooser.preparedText == nil)
        chooser.close()
        #expect(!chooser.allowsInteraction(currentOwner: fixture.owner))
        chooser.prepare(current, currentOwner: { fixture.owner })
        browser.search()
        browser.edit(\.text, to: "after-close")
        #expect(!chooser.preparing && chooser.preparedText == nil && browser.page == nil)
        #expect(browser.pageStatus == .idle && browser.draft.text.isEmpty)
    }

    @Test("Explicit Add denies changed draft, stale preview, stale owner and repeated selection")
    func explicitAddAdmission() async throws {
        let fixture = try makeFixture()
        let db = fixture.db, owner = fixture.owner
        let scope = try #require(ManualGuideChatPreviewScope(sessionID: owner.scope.chatID,
            projectID: owner.scope.projectID, projectRoot: owner.scope.projectPath, sessionDirectory: owner.scope.chatDirectory))
        let receipt = try #require(try db.captureManualGuideChatPreview(scope: scope, expectedStorage: owner.storage))
        let revision = UUID()
        func target(_ text: String) throws -> ManualGuideDraftTarget {
            let contents = try #require(ManualGuideDraftContents(text: text, files: [], images: []))
            return try #require(ManualGuideDraftTarget(sessionID: "chat", revision: revision, contents: contents))
        }
        let original = try target("User's own draft")
        let result = try #require(ManualGuideChooserSession(owner: owner, receipt: receipt, database: db,
            chatTitle: "Synthetic", language: .english, draftTarget: original))
        let browser = result.browser
        browser.search()
        try await wait { browser.pageStatus == .ready }
        let hit = try #require(browser.page?.hits.first)
        browser.togglePreview(hit.editionID, inHistory: false, presented: browser.pageRevision)
        try await wait { browser.manualPreview != nil }
        let preview = try #require(browser.manualPreview)
        result.prepare(preview, currentOwner: { owner })
        try await wait { result.preparedText != nil }
        var applied: [String] = []
        let apply: (ComposerCommandPresentationOwner, ManualGuideDraftTarget, String, ManualGuideChatPreviewReceipt) -> Bool = { actual, target, text, _ in
            guard actual == owner, target.matches(original) else { return false }
            applied.append(text)
            return true
        }
        #expect(!result.appendPrepared(previewID: UUID(), currentOwner: { owner }, currentDraft: { original }, apply: apply))
        #expect(!result.appendPrepared(previewID: preview.id, currentOwner: { nil }, currentDraft: { original }, apply: apply))
        let changed = try target("Changed draft")
        #expect(!result.appendPrepared(previewID: preview.id, currentOwner: { owner }, currentDraft: { changed }, apply: apply))
        #expect(result.unavailable && applied.isEmpty)
        #expect(!result.appendPrepared(previewID: preview.id, currentOwner: { owner }, currentDraft: { original }, apply: apply))
        result.prepare(preview, currentOwner: { owner })
        try await wait { result.preparedText != nil }
        let literal = try #require(result.preparedText)
        #expect(result.appendPrepared(previewID: preview.id, currentOwner: { owner }, currentDraft: { original }, apply: apply))
        #expect(applied.count == 1 && applied.first?.utf8.elementsEqual(("User's own draft\n\n" + literal).utf8) == true)
        #expect(!result.appendPrepared(previewID: preview.id, currentOwner: { owner }, currentDraft: { original }, apply: apply))
        #expect(fixture.sql.totalChanges == fixture.changes)
        #expect(try fixture.sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        let slash = try #require(ManualGuideDraftContents(text: "/remember example", files: [], images: []))
        #expect(ManualGuideDraftTarget(sessionID: "chat", revision: revision, contents: slash) == nil)
    }

    @Test("A changed owner during the asynchronous exact check cannot publish even public literal text")
    func staleOwnerDuringPreparation() async throws {
        let fixture = try makeFixture()
        let chooser = fixture.chooser, browser = chooser.browser
        browser.search()
        try await wait { browser.pageStatus == .ready }
        let page = try #require(browser.page)
        let hit = try #require(page.hits.first)
        browser.togglePreview(hit.editionID, inHistory: false, presented: browser.pageRevision)
        try await wait { browser.manualPreview != nil }
        let preview = try #require(browser.manualPreview)
        var current: ComposerCommandPresentationOwner? = fixture.owner
        chooser.prepare(preview, currentOwner: { current })
        current = nil
        try await wait { !chooser.preparing }
        #expect(chooser.preparedText == nil)
        chooser.close()
        #expect(fixture.sql.totalChanges == fixture.changes)
    }

    @Test("Explicit actual chooser task metadata uses only user-entered terms and declared stack, no body or draft")
    func explicitTaskMetadata() async throws {
        let fixture = try makeFixture(taskCatalog: true)
        let chooser = fixture.chooser
        let browser = chooser.browser
        #expect(chooser.taskMetadataStatus == .idle)
        browser.edit(\.text, to: "cursor pagination")
        chooser.editTaskStack("swift")
        #expect(chooser.taskMetadataStatus == .idle)
        let status = sqlite3_set_authorizer(fixture.sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table), field = column.map { String(cString: $0) }
            if name == "versioned_skill_body" && field == "markdown_utf8" { return SQLITE_DENY }
            if name == "versioned_skill_edition" && field == "license_notice" { return SQLITE_DENY }
            if name == "sessions" && (field == "draft_text" || field == "draft_attachments") { return SQLITE_DENY }
            if name.contains("draft") || ["messages", "message_parts", "personal_skill_note",
                "versioned_skill_reference_note", "versioned_skill_reference_head",
                "versioned_skill_verification"].contains(name) { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(fixture.sql.handle, nil, nil) }
        // Verify the fixture actually refuses the two real SQLite draft columns.
        #expect(throws: (any Error).self) { try fixture.sql.scalar("SELECT draft_text FROM main.sessions LIMIT 1") }
        #expect(throws: (any Error).self) { try fixture.sql.scalar("SELECT draft_attachments FROM main.sessions LIMIT 1") }
        chooser.searchTaskMetadata(currentOwner: { fixture.owner })
        try await wait { chooser.taskMetadataStatus != .loading }
        let hits = try #require(chooser.displayedTaskMetadata(currentOwner: fixture.owner))
        #expect(hits.count == 1)
        let hit = try #require(hits.first)
        #expect(hit.edition.guideID == "task-cursor" && hit.edition.sourceRevision == "synthetic-r1")
        #expect(hit.edition.sourceLocator == "fixture/task-cursor.md")
        #expect(hit.edition.versionLabel == "v1" && hit.exactDeclaredStack == "swift")
        #expect(hit.matchedTopics.map(\.token) == ["cursor", "pagination"])
        #expect(browser.bodies.isEmpty && chooser.preparedText == nil)
        #expect(chooser.displayedTaskMetadata(currentOwner: nil) == nil)
        chooser.editTaskStack("rust")
        #expect(chooser.displayedTaskMetadata(currentOwner: fixture.owner) == nil)
        chooser.editTaskStack("swift")
        var live: ComposerCommandPresentationOwner? = fixture.owner
        chooser.searchTaskMetadata(currentOwner: { live })
        live = nil
        try await wait { chooser.taskMetadataStatus != .loading }
        #expect(chooser.displayedTaskMetadata(currentOwner: fixture.owner) == nil)
        chooser.close()
        #expect(browser.bodies.isEmpty && chooser.preparedText == nil)
        #expect(fixture.sql.totalChanges == fixture.changes)
        _ = sqlite3_set_authorizer(fixture.sql.handle, nil, nil)
        let draft = try fixture.db.getSessionDraft(sessionId: "chat")
        #expect(draft.text == "User's own draft" && draft.attachmentsJSON == "User attachments")
    }

    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let changes: Int
        let owner: ComposerCommandPresentationOwner
        let chooser: ManualGuideChooserSession
        let bridgeWitness: NSObject
        let text: String
    }

    private func makeFixture(taskCatalog: Bool = false) throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sentinel = ChatSession.standaloneProjectKey
        try db.insertSession(id: "chat", projectId: sentinel, title: "Synthetic", directory: sentinel)
        try db.setSessionDraft(sessionId: "chat", text: "User's own draft", attachmentsJSON: "User attachments")
        let text = "Synthetic literal source e\u{301}\n[example](https://example.invalid)"
        let bytes = Data(text.utf8)
        let digest = VersionedSkillCatalogIdentity.digest(bytes)
        let item = VersionedSkillImportEdition(guideID: "manual-synthetic", versionLabel: "v1",
            sourceOrigin: "synthetic", sourceLocator: "local:chooser", sourceRevision: "synthetic-r1",
            licenseID: "MIT", licenseNotice: "Synthetic notice", authorDeclared: "Synthetic author",
            name: "Synthetic reference", summary: "Inert metadata", category: "synthetic", tags: [],
            stack: nil, declaredRequirements: nil, content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: digest), head: .ifAbsent)
        _ = try db.importReviewedSkillEditions([item], expectedGeneration: generation)
        if taskCatalog {
            for (id, title, stack) in [("task-cursor", "Cursor pagination", "swift"),
                                       ("foreign-stack", "Cursor pagination", "rust"),
                                       ("task-socket", "Socket timeout", "swift"),
                                       ("unsafe-source", "Cursor pagination", "swift")] {
                let guide = VersionedSkillImportEdition(guideID: id, versionLabel: "v1",
                    sourceOrigin: "synthetic",
                    sourceLocator: id == "unsafe-source" ? "local:" + id : "fixture/" + id + ".md",
                    sourceRevision: "synthetic-r1",
                    licenseID: "MIT", licenseNotice: "Synthetic notice", name: title, summary: title,
                    category: "synthetic", tags: [title], stack: [stack], declaredRequirements: nil,
                    content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: digest), head: .ifAbsent)
                _ = try db.importReviewedSkillEditions([guide], expectedGeneration: generation)
            }
        }
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let selected = WorkspaceSceneSelectionScope(projectID: nil, projectPath: nil, chatID: "chat", chatDirectory: sentinel)
        let scope = try #require(ManualGuideChatPreviewScope(sessionID: "chat", projectID: nil,
                                                              projectRoot: nil, sessionDirectory: sentinel))
        let captured = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: storage)
        let receipt = try #require(captured)
        let bridge = NSObject()
        let owner = ComposerCommandPresentationOwner(sceneID: UUID(), attachmentID: UUID(), localVisitID: nil,
            scope: selected, backendVisit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1),
            feedVisitID: UUID(), bridgeIdentity: ObjectIdentifier(bridge), storage: storage)
        let chooser = try #require(ManualGuideChooserSession(owner: owner, receipt: receipt,
            database: db, chatTitle: "Synthetic", language: .english))
        return .init(db: db, sql: sql, changes: sql.totalChanges, owner: owner, chooser: chooser,
                     bridgeWitness: bridge, text: text)
    }

    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }
}

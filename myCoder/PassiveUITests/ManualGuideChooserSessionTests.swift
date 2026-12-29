import Foundation
import class SQLite.Connection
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

    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let changes: Int
        let owner: ComposerCommandPresentationOwner
        let chooser: ManualGuideChooserSession
        let bridgeWitness: NSObject
        let text: String
    }

    private func makeFixture() throws -> Fixture {
        let db = DatabaseManager.createInMemory()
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

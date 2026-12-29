import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Pure manual local guide draft proposal", .serialized)
struct ManualGuideDraftAdmissionTests {
    @Test("One actual exact reviewed receipt extends only the same draft with source and literal body")
    func appendOneLiteralValue() throws {
        let fixture = try makeFixture()
        let file = FileInfo(name: "fixture.txt", type: .unknown, path: "/synthetic/fixture.txt")
        let image = ClipboardImage(base64: "YQ==")
        let originalText = "Original draft e\u{301}"
        let draft = try #require(ManualGuideDraftContents(text: originalText, files: [file], images: [image]))
        let chooser = UUID(), preview = UUID(), draftEpoch = UUID()
        let admission = try #require(ManualGuideDraftAdmission(owner: fixture.owner, chooserVisit: chooser, previewVisit: preview,
            reference: fixture.reference, draftRevision: draftEpoch, sessionID: "chat", draft: draft, editable: true))
        let output = try admission.proposedText(database: fixture.db,
            currentOwner: fixture.owner, chooserVisit: chooser, previewVisit: preview, draftRevision: draftEpoch, sessionID: "chat",
            currentDraft: draft, editable: true)
        let text = try #require(output)
        #expect(text.utf8.starts(with: originalText.utf8))
        #expect(text.utf8.suffix(fixture.reference.markdown.utf8.count).elementsEqual(fixture.reference.markdown.utf8))
        #expect(text.contains("Version: 1.0") && text.contains("Source revision: synthetic-r1"))
        #expect(text.contains(fixture.reference.bodySHA256) && text.contains("Synthetic notice"))
        // A proposal is only returned as a string; neither original input nor attached objects are mutated.
        #expect(draft.text.utf8.elementsEqual(originalText.utf8) && file.path == "/synthetic/fixture.txt")
        #expect(image.base64 == "YQ==")
        let repeated = try admission.proposedText(database: fixture.db,
            currentOwner: fixture.owner, chooserVisit: chooser, previewVisit: preview, draftRevision: draftEpoch, sessionID: "chat",
            currentDraft: draft, editable: true)
        #expect(repeated == nil)
    }

    @Test("Foreign scene, backend A→B→A, changed draft, stale chooser or queued draft refuse proposal")
    func staleOwnerAndDraft() throws {
        let fixture = try makeFixture()
        var file = FileInfo(name: "fixture.txt", type: .unknown, path: "/synthetic/a")
        let image = ClipboardImage(base64: "YQ==")
        let draft = try #require(ManualGuideDraftContents(text: "Draft é", files: [file], images: [image]))
        let chooser = UUID(), preview = UUID(), draftEpoch = UUID()
        let base = try #require(ManualGuideDraftAdmission(owner: fixture.owner, chooserVisit: chooser, previewVisit: preview,
            reference: fixture.reference, draftRevision: draftEpoch, sessionID: "chat", draft: draft, editable: true))
        let otherScene = replacing(fixture.owner, scene: UUID())
        let visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: fixture.owner.backendVisit.projectOwnershipEpoch,
            chatOwnershipEpoch: fixture.owner.backendVisit.chatOwnershipEpoch + 1)
        let returned = replacing(fixture.owner, visit: visit)
        let otherFeed = replacing(fixture.owner, feed: UUID())
        let otherAttachment = replacing(fixture.owner, attachment: UUID())
        let foreignBridge = NSObject()
        let otherBridge = replacing(fixture.owner, bridge: ObjectIdentifier(foreignBridge))
        let otherScope = replacing(fixture.owner, scope: .init(projectID: "project",
            projectPath: "/synthetic/other", chatID: "chat", chatDirectory: "/synthetic/project"))
        let canonicallySame = try #require(ManualGuideDraftContents(text: "Draft e\u{301}", files: [file], images: [image]))
        let replacedImage = try #require(ManualGuideDraftContents(text: draft.text, files: [file],
                                             images: [ClipboardImage(base64: image.base64)]))
        file.path = "/synthetic/b"
        let movedFile = try #require(ManualGuideDraftContents(text: draft.text, files: [file], images: [image]))
        let attempts: [(ComposerCommandPresentationOwner?, UUID, UUID, UUID, String, ManualGuideDraftContents, Bool)] = [
            (nil, chooser, preview, draftEpoch, "chat", draft, true),
            (otherScene, chooser, preview, draftEpoch, "chat", draft, true),
            (returned, chooser, preview, draftEpoch, "chat", draft, true),
            (otherFeed, chooser, preview, draftEpoch, "chat", draft, true),
            (otherAttachment, chooser, preview, draftEpoch, "chat", draft, true),
            (otherBridge, chooser, preview, draftEpoch, "chat", draft, true),
            (otherScope, chooser, preview, draftEpoch, "chat", draft, true),
            (fixture.owner, UUID(), preview, draftEpoch, "chat", draft, true),
            (fixture.owner, chooser, UUID(), draftEpoch, "chat", draft, true),
            (fixture.owner, chooser, preview, UUID(), "chat", draft, true),
            (fixture.owner, chooser, preview, draftEpoch, "other", draft, true),
            (fixture.owner, chooser, preview, draftEpoch, "chat", canonicallySame, true),
            (fixture.owner, chooser, preview, draftEpoch, "chat", replacedImage, true),
            (fixture.owner, chooser, preview, draftEpoch, "chat", movedFile, true),
            (fixture.owner, chooser, preview, draftEpoch, "chat", draft, false)
        ]
        for (owner, token, currentPreview, epoch, session, currentDraft, editable) in attempts {
            let result = try base.proposedText(database: fixture.db,
                currentOwner: owner, chooserVisit: token, previewVisit: currentPreview, draftRevision: epoch, sessionID: session,
                currentDraft: currentDraft, editable: editable)
            #expect(result == nil)
        }
        #expect(ManualGuideDraftAdmission(owner: fixture.owner, chooserVisit: chooser, previewVisit: preview,
                                         reference: fixture.reference, draftRevision: draftEpoch, sessionID: "chat", draft: draft, editable: false) == nil)
    }

    @Test("Hide/restore and same-handle reset revoke the exact draft proposal before text can be returned")
    func staleShelf() throws {
        let fixture = try makeFixture()
        let draft = try #require(ManualGuideDraftContents(text: "", files: [], images: []))
        let chooser = UUID(), preview = UUID(), draftEpoch = UUID()
        let base = try #require(ManualGuideDraftAdmission(owner: fixture.owner, chooserVisit: chooser, previewVisit: preview,
            reference: fixture.reference, draftRevision: draftEpoch, sessionID: "chat", draft: draft, editable: true))
        let selected = try #require(fixture.page.hits.first)
        try fixture.db.setVersionedSkillHiddenInShelf(true, selected: selected, page: fixture.page)
        let hidden = try base.proposedText(database: fixture.db,
            currentOwner: fixture.owner, chooserVisit: chooser, previewVisit: preview, draftRevision: draftEpoch,
            sessionID: "chat", currentDraft: draft, editable: true)
        #expect(hidden == nil)
        let hiddenQuery = try #require(VersionedSkillSearchQuery(text: "", shelfVisibility: .hidden))
        let hiddenPage = try #require(try fixture.db.searchVersionedSkills(hiddenQuery,
            expectedGeneration: fixture.owner.storage.generation))
        let hiddenHit = try #require(hiddenPage.hits.first)
        try fixture.db.setVersionedSkillHiddenInShelf(false, selected: hiddenHit, page: hiddenPage)
        let restoredOld = try base.proposedText(database: fixture.db,
            currentOwner: fixture.owner, chooserVisit: chooser, previewVisit: preview, draftRevision: draftEpoch,
            sessionID: "chat", currentDraft: draft, editable: true)
        #expect(restoredOld == nil)
        try fixture.db.reset()
        let reset = try base.proposedText(database: fixture.db,
            currentOwner: fixture.owner, chooserVisit: chooser, previewVisit: preview, draftRevision: draftEpoch,
            sessionID: "chat", currentDraft: draft, editable: true)
        #expect(reset == nil)
    }

    private struct Fixture {
        let db: DatabaseManager
        let page: VersionedSkillSearchPage
        let reference: VersionedSkillManualDraftReference
        let owner: ComposerCommandPresentationOwner
        let bridgeWitness: NSObject
    }

    private func makeFixture() throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let text = "Synthetic inert reference with literal [label](https://example.invalid).\n"
        let bytes = Data(text.utf8)
        let digest = VersionedSkillCatalogIdentity.digest(bytes)
        let review = VersionedSkillImportEdition(guideID: "synthetic-manual", versionLabel: "1.0",
            sourceOrigin: "synthetic", sourceLocator: "local:fixture", sourceRevision: "synthetic-r1",
            licenseID: "MIT", licenseNotice: "Synthetic notice", authorDeclared: "Synthetic author",
            name: "Synthetic reference", summary: "Inert metadata", category: "synthetic", tags: [],
            stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: digest), head: .ifAbsent)
        let item = try #require(try db.importReviewedSkillEditions([review], expectedGeneration: generation).first)
        let query = try #require(VersionedSkillSearchQuery(text: "", shelfVisibility: .visible))
        let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        let disclosed = try #require(try db.readVersionedSkillEditionBody(guideID: review.guideID,
            editionID: item.editionID, expectedDigest: digest, expectedGeneration: generation))
        let reference = try #require(try db.prepareVersionedSkillManualDraftReference(disclosed, page: page))
        let scope = WorkspaceSceneSelectionScope(projectID: "project", projectPath: "/synthetic/project",
                                                  chatID: "chat", chatDirectory: "/synthetic/project")
        let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let bridge = NSObject()
        let owner = ComposerCommandPresentationOwner(sceneID: UUID(), attachmentID: UUID(), localVisitID: nil,
            scope: scope, backendVisit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1),
            feedVisitID: UUID(), bridgeIdentity: ObjectIdentifier(bridge), storage: storage)
        return .init(db: db, page: page, reference: reference, owner: owner, bridgeWitness: bridge)
    }

    private func replacing(_ original: ComposerCommandPresentationOwner, scene: UUID? = nil,
                           visit: WorkspaceSceneBackendVisit? = nil, feed: UUID? = nil, attachment: UUID? = nil,
                           bridge: ObjectIdentifier? = nil, scope: WorkspaceSceneSelectionScope? = nil)
        -> ComposerCommandPresentationOwner {
        .init(sceneID: scene ?? original.sceneID, attachmentID: attachment ?? original.attachmentID,
              localVisitID: original.localVisitID, scope: scope ?? original.scope,
              backendVisit: visit ?? original.backendVisit, feedVisitID: feed ?? original.feedVisitID,
              bridgeIdentity: bridge ?? original.bridgeIdentity, storage: original.storage)
    }
}

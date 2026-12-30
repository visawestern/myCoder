import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Recorded collection visit and row ownership")
struct RecordedContextCollectionOwnershipTests {
    @Test("Exact backend epoch and directory bytes change the visit; old row identity remains distinct")
    func sameIDReturnCannotBorrowFact() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let root = "/synthetic-e\u{0301}"
        let alias = "/synthetic-\u{00E9}"
        let scene = UUID(), visit = UUID(), projectEpoch = UUID()
        let scope = WorkspaceSceneSelectionScope(projectID: root, projectPath: root, chatID: "chat", chatDirectory: root)
        let aliasScope = WorkspaceSceneSelectionScope(projectID: root, projectPath: root, chatID: "chat", chatDirectory: alias)
        let backend = WorkspaceSceneBackendVisit(projectOwnershipEpoch: projectEpoch, chatOwnershipEpoch: 1)
        let returned = WorkspaceSceneBackendVisit(projectOwnershipEpoch: projectEpoch, chatOwnershipEpoch: 3)
        let original = ContextCollectionRecordingVisit(sceneID: scene, scope: scope, backendVisit: backend,
            feedVisitID: visit, bridgeIdentity: ObjectIdentifier(db), generation: generation)
        let changedEpoch = ContextCollectionRecordingVisit(sceneID: scene, scope: scope, backendVisit: returned,
            feedVisitID: visit, bridgeIdentity: ObjectIdentifier(db), generation: generation)
        let changedBytes = ContextCollectionRecordingVisit(sceneID: scene, scope: aliasScope, backendVisit: backend,
            feedVisitID: visit, bridgeIdentity: ObjectIdentifier(db), generation: generation)
        #expect(root == alias && !root.utf8.elementsEqual(alias.utf8))
        #expect(original != changedEpoch && original != changedBytes)

        let timestamp = Date(timeIntervalSinceReferenceDate: 0.125)
        let owner = ContextCollectionRecordingOwner(visit: original, messageID: Data("owner".utf8), messageTimestamp: timestamp)
        let intended = Message(id: "owner", role: .user, content: "", timestamp: timestamp)
        let replacement = Message(id: "owner", role: .user, content: "", timestamp: timestamp.addingTimeInterval(1))
        let assistant = Message(id: "owner", role: .assistant, content: "", timestamp: timestamp)
        let other = Message(id: "other", role: .user, content: "", timestamp: timestamp)
        #expect(owner.identifies(intended))
        #expect(!owner.identifies(replacement) && !owner.identifies(assistant) && !owner.identifies(other))
    }

    @Test("A changed same-scene native attachment revokes prior material ordering only")
    func materialAttachment() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let root = "/synthetic-material"
        let scope = WorkspaceSceneSelectionScope(projectID: root, projectPath: root, chatID: "chat", chatDirectory: root)
        let backend = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let visit = ContextCollectionRecordingVisit(sceneID: UUID(), scope: scope, backendVisit: backend,
            feedVisitID: UUID(), bridgeIdentity: ObjectIdentifier(db), generation: generation)
        let localVisit = UUID()
        let attachment = UUID()
        let presentation = ComposerCommandPresentationOwner(sceneID: visit.sceneID, attachmentID: attachment,
            localVisitID: localVisit, scope: scope, backendVisit: backend, feedVisitID: visit.feedVisitID,
            bridgeIdentity: visit.bridgeIdentity, storage: storage)
        let sameSceneRemount = ComposerCommandPresentationOwner(sceneID: visit.sceneID, attachmentID: UUID(),
            localVisitID: localVisit, scope: scope, backendVisit: backend, feedVisitID: visit.feedVisitID,
            bridgeIdentity: visit.bridgeIdentity, storage: storage)
        let first = try #require(PointMaterialPresentationStamp(presentation: presentation, visit: visit))
        let second = try #require(PointMaterialPresentationStamp(presentation: sameSceneRemount, visit: visit))
        #expect(first != second)
        #expect(PointMaterialPresentationStamp(presentation: nil, visit: visit) == nil)
        #expect(first == PointMaterialPresentationStamp(presentation: presentation, visit: visit))
    }
}

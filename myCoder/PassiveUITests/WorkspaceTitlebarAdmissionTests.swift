import Foundation
import Testing
import MyCoderStorage
@testable import MyCoderUI

/// Passive ownership checks only; no tab operation, project file, provider,
/// clipboard, user settings, or application command is executed.
@MainActor
@Suite("Primary titlebar action admission")
struct WorkspaceTitlebarAdmissionTests {
    @Test("Only the live primary or genuinely direct mount presents the shared tabs")
    func primaryOnlyAndNativeReopen() throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: FileManager.default.temporaryDirectory)
        let backend = snapshot()
        let visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let stateOwner = NSObject()
        let primaryID = UUID()
        let secondaryID = UUID()
        let originalBacking = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let primary = WorkspacePanelVisibilityPresentation(ownerID: primaryID, primaryBacking: originalBacking)
        let secondary = WorkspacePanelVisibilityPresentation(ownerID: secondaryID)
        let primaryHolder = WorkspaceSceneSelectionPresentation(ownerID: primaryID, bridge: bridge, initial: backend)
        let secondaryHolder = WorkspaceSceneSelectionPresentation(ownerID: secondaryID, bridge: bridge, initial: backend)
        let attachment = UUID()
        primary.attachWindow(attachment, visible: true)
        secondary.attachWindow(UUID(), visible: true)
        #expect(WorkspaceTitlebarAdmission.canPresent(scene: primaryHolder, sceneID: primaryID, panel: primary,
            backend: backend, bridge: bridge))
        #expect(!WorkspaceTitlebarAdmission.canPresent(scene: secondaryHolder, sceneID: secondaryID, panel: secondary,
            backend: backend, bridge: bridge))
        #expect(!WorkspaceTitlebarAdmission.canPresent(scene: primaryHolder, sceneID: secondaryID, panel: primary,
            backend: backend, bridge: bridge))
        #expect(WorkspaceTitlebarAdmission.canPresent(scene: nil, sceneID: nil, panel: nil,
            backend: backend, bridge: bridge))
        #expect(!WorkspaceTitlebarAdmission.canPresent(scene: nil, sceneID: primaryID, panel: nil,
            backend: backend, bridge: bridge))

        func stamp(_ currentVisit: WorkspaceSceneBackendVisit) -> WorkspaceTitlebarAdmission.Stamp? {
            WorkspaceTitlebarAdmission.stamp(stateOwner: stateOwner, scene: primaryHolder, sceneID: primaryID,
                panel: primary, backend: backend, backendVisit: currentVisit, bridge: bridge)
        }
        let tabs = fixtureTabs()
        let first = try #require(WorkspaceTitlebarAdmission.capture(stamp: stamp(visit), tabs: tabs, target: tabs[0]))
        #expect(WorkspaceTitlebarAdmission.isCurrent(first, stamp: stamp(visit), tabs: tabs))
        primary.setWindowVisible(false, attachmentID: attachment)
        #expect(stamp(visit) == nil)
        #expect(!WorkspaceTitlebarAdmission.isCurrent(first, stamp: stamp(visit), tabs: tabs))
        primary.setWindowVisible(true, attachmentID: attachment)
        #expect(stamp(visit) != nil)
        #expect(!WorkspaceTitlebarAdmission.isCurrent(first, stamp: stamp(visit), tabs: tabs))
        let reopened = try #require(WorkspaceTitlebarAdmission.capture(stamp: stamp(visit), tabs: tabs, target: tabs[0]))
        #expect(WorkspaceTitlebarAdmission.isCurrent(reopened, stamp: stamp(visit), tabs: tabs))

        // The original backend scope may look identical after A→B→A.
        let returnedVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: visit.projectOwnershipEpoch,
            chatOwnershipEpoch: 3)
        #expect(!WorkspaceTitlebarAdmission.isCurrent(reopened, stamp: stamp(returnedVisit), tabs: tabs))
        primary.closeWindow(attachment)
        #expect(stamp(visit) == nil)
    }

    @Test("Stale target, changed tab ordering and exact aliases deny existing tab callbacks")
    func exactTabListAndUniqueReceipt() throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: FileManager.default.temporaryDirectory)
        let backend = snapshot()
        let stateOwner = NSObject()
        let stamp = try #require(WorkspaceTitlebarAdmission.stamp(stateOwner: stateOwner, scene: nil, sceneID: nil,
            panel: nil, backend: backend,
            backendVisit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1), bridge: bridge))
        let tabs = fixtureTabs()
        let captured = try #require(WorkspaceTitlebarAdmission.capture(stamp: stamp, tabs: tabs, target: tabs[0]))
        let newDialog = try #require(WorkspaceTitlebarAdmission.capture(stamp: stamp, tabs: tabs, target: tabs[0]))
        #expect(captured != newDialog)
        #expect(WorkspaceTitlebarAdmission.isCurrent(captured, stamp: stamp, tabs: tabs))
        #expect(!WorkspaceTitlebarAdmission.isCurrent(captured, stamp: stamp, tabs: Array(tabs.reversed())))
        var changed = tabs
        changed[0] = .init(id: tabs[0].id, directory: tabs[0].directory, title: tabs[0].title, pinned: true)
        #expect(!WorkspaceTitlebarAdmission.isCurrent(captured, stamp: stamp, tabs: changed))
        #expect(WorkspaceTitlebarAdmission.capture(stamp: stamp, tabs: changed, target: tabs[0]) == nil)

        let composed = "chat-é"
        let decomposed = composed.decomposedStringWithCanonicalMapping
        try #require(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
        let exact = WorkspaceTitlebarTabIdentity(id: composed, directory: "/fixture", title: "First", pinned: false)
        let alias = WorkspaceTitlebarTabIdentity(id: decomposed, directory: "/fixture", title: "First", pinned: false)
        #expect(WorkspaceTitlebarAdmission.capture(stamp: stamp, tabs: [exact, alias], target: exact) == nil)
        #expect(WorkspaceTitlebarAdmission.capture(stamp: stamp, tabs: [exact], target: alias) == nil)
    }

    private func snapshot() -> WorkspaceSceneSelectionSnapshot {
        .init(scope: .init(projectID: "project", projectPath: "/fixture", chatID: "chat-a", chatDirectory: "/fixture"),
              projectTitle: "Synthetic project", chatTitle: "Synthetic chat")
    }

    private func fixtureTabs() -> [WorkspaceTitlebarTabIdentity] {
        [.init(id: "chat-a", directory: "/fixture", title: "A", pinned: false),
         .init(id: "chat-b", directory: "/fixture", title: "B", pinned: true)]
    }
}

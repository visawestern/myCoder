import Foundation
import Testing
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@Suite("Settings command routing without model or project execution")
struct ComposerCommandSettingsRoutingTests {
    @Test("Only complete local actions can run from Settings")
    func settingsActions() {
        for command in BuiltInSlashCommand.allCases {
            switch command {
            case .plan, .review, .test, .commit, .pr, .todo, .context, .verify:
                #expect(ComposerCommandRequest.settingsAction(for: command) == .run(command))
                #expect(ComposerCommandRequest.canRunFromSettings(command))
            case .remember, .summarize, .compact, .explain, .fix, .refactor, .document, .debug:
                #expect(ComposerCommandRequest.settingsAction(for: command) == .draft("/" + command.name + " "))
                #expect(!ComposerCommandRequest.canRunFromSettings(command))
            case .goal:
                #expect(ComposerCommandRequest.settingsAction(for: command) == nil)
                #expect(!ComposerCommandRequest.canRunFromSettings(command))
            }
        }
    }

    @Test("Custom Settings insertion drafts the command without reading or expanding its template")
    func customSettingsAction() {
        let enabled = CommandEntry(id: "fixture", name: "describe-topic", path: "/synthetic/commands/describe-topic.md")
        var disabled = enabled
        disabled.isEnabled = false
        let collision = CommandEntry(id: "alias", name: "plan", path: "/synthetic/commands/plan.md")
        #expect(ComposerCommandRequest.settingsAction(forCustom: enabled) == .draft("/describe-topic "))
        #expect(ComposerCommandRequest.settingsAction(forCustom: disabled) == nil)
        #expect(ComposerCommandRequest.settingsAction(forCustom: collision) == nil)
    }

    @Test("A stale custom Settings button is denied before drafting, even at the same name")
    func currentCustomSettingsAction() {
        let original = CommandEntry(id: "/synthetic/command.md", name: "command", path: "/synthetic/command.md")
        let replacement = CommandEntry(id: "/synthetic/other.md", name: "command", path: "/synthetic/other.md")
        var disabled = original
        disabled.isEnabled = false
        var checked: [String] = []
        let offered = ComposerCommandRequest.refreshedCustomSettingsAction(offered: original,
            current: [original], isAvailable: { checked.append($0.path); return true })
        #expect(offered == .draft("/command "))
        #expect(checked == [original.path])
        for rows in [[CommandEntry](), [disabled], [replacement]] {
            let stale = ComposerCommandRequest.refreshedCustomSettingsAction(offered: original,
                current: rows, isAvailable: { _ in Issue.record("Retired row checked its file"); return true })
            #expect(stale == nil)
        }
        let unavailable = ComposerCommandRequest.refreshedCustomSettingsAction(offered: original,
            current: [original], isAvailable: { _ in false })
        #expect(unavailable == nil)
    }

    @MainActor
    @Test("Delayed presentation binds actual admission, exact visit and prepared database connection")
    func presentationOwner() throws {
        let sceneID = UUID()
        let attachment = UUID()
        let feed = UUID()
        let visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let path = "/synthetic/\u{00e9}"
        let alias = path.decomposedStringWithCanonicalMapping
        let scope = WorkspaceSceneSelectionScope(projectID: "p", projectPath: path, chatID: "a", chatDirectory: path)
        let backend = WorkspaceSceneSelectionSnapshot(scope: scope, projectTitle: nil, chatTitle: nil)
        let database = DatabaseManager.createInMemory()
        try #require(database.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: URL(fileURLWithPath: "/synthetic"))
        let foreignBridge = DatabaseBridge(db: database, projectHomeDirectory: URL(fileURLWithPath: "/synthetic"))
        let panel = WorkspacePanelVisibilityPresentation(ownerID: sceneID)
        panel.attachWindow(attachment, visible: true)
        let scene = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge, initial: backend)
        let capture = ComposerCommandPresentationOwner.capture

        let origin = try #require(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge))
        #expect(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge) == origin)
        #expect(capture(UUID(), scene, panel, backend, visit, feed, bridge, bridge) == nil)
        #expect(capture(sceneID, scene, panel, backend, visit, feed, bridge, foreignBridge) == nil)
        #expect(capture(sceneID, scene, panel, backend, visit, UUID(), bridge, bridge) != origin)
        let returnedVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: visit.projectOwnershipEpoch,
                                                       chatOwnershipEpoch: 3)
        #expect(capture(sceneID, scene, panel, backend, returnedVisit, feed, bridge, bridge) != origin)

        let aliasScope = WorkspaceSceneSelectionScope(projectID: "p", projectPath: alias, chatID: "a", chatDirectory: alias)
        let aliasBackend = WorkspaceSceneSelectionSnapshot(scope: aliasScope, projectTitle: nil, chatTitle: nil)
        #expect(path == alias && !path.utf8.elementsEqual(alias.utf8))
        #expect(capture(sceneID, scene, panel, aliasBackend, visit, feed, bridge, bridge) == nil)
        #expect(scene.selectLocal(aliasBackend, sceneID: sceneID, bridge: bridge, isPrimary: false))
        #expect(scene.selectLocal(backend, sceneID: sceneID, bridge: bridge, isPrimary: false))
        #expect(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge) != origin)

        panel.detachWindow(attachment)
        #expect(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge) == nil)
        panel.attachWindow(UUID(), visible: true)
        let beforeReset = try #require(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge))
        #expect(beforeReset.attachmentID != origin.attachmentID)

        // Even same-handle teardown retires the old prepared read generation.
        try database.reset()
        #expect(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge) == nil)
        let freshScene = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge, initial: backend)
        let afterSameHandleReset = try #require(capture(sceneID, freshScene, panel, backend, visit, feed, bridge, bridge))
        #expect(afterSameHandleReset.storage.generation != beforeReset.storage.generation)
        #expect(afterSameHandleReset.storage.schemaVersion != beforeReset.storage.schemaVersion)
        #expect(afterSameHandleReset.bridgeIdentity == beforeReset.bridgeIdentity)
        #expect(afterSameHandleReset != beforeReset)

        database.disconnectForReset()
        #expect(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge) == nil)
        #expect(capture(sceneID, freshScene, panel, backend, visit, feed, bridge, bridge) == nil)
        database.reopenAfterReset()
        #expect(capture(sceneID, scene, panel, backend, visit, feed, bridge, bridge) == nil)
        #expect(capture(sceneID, freshScene, panel, backend, visit, feed, bridge, bridge) == nil)
        let newScene = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge, initial: backend)
        let afterReset = try #require(capture(sceneID, newScene, panel, backend, visit, feed, bridge, bridge))
        #expect(afterReset.bridgeIdentity == beforeReset.bridgeIdentity)
        #expect(afterReset.storage.generation != beforeReset.storage.generation)
        #expect(afterReset.storage.generation != afterSameHandleReset.storage.generation)
    }

    @MainActor
    @Test("A Settings action stays with its original scene, attachment, backend visit and database")
    func exactOwner() throws {
        let sceneA = UUID()
        let sceneB = UUID()
        let attachment = UUID()
        let initial = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let returned = WorkspaceSceneBackendVisit(projectOwnershipEpoch: initial.projectOwnershipEpoch,
                                                  chatOwnershipEpoch: 3)
        let anotherProject = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let database = DatabaseManager.createInMemory()
        let generation = try #require(database.startupReadReceipt)
        let stamp = try #require(database.localCommandStorageStamp(expectedGeneration: generation))
        let foreign = DatabaseManager.createInMemory()
        let foreignGeneration = try #require(foreign.startupReadReceipt)
        let foreignStamp = try #require(foreign.localCommandStorageStamp(expectedGeneration: foreignGeneration))
        let bridge = ObjectIdentifier(database)
        let otherBridge = ObjectIdentifier(foreign)
        let envelope = ComposerCommandEnvelope(originSceneID: sceneA, attachmentID: attachment,
            backendVisit: initial, bridgeIdentity: bridge, storage: stamp, action: .draft("/summarize "))
        #expect(envelope.request(for: sceneA, attachment: attachment, currentVisit: initial,
            currentBridge: bridge, currentStorage: stamp) == .draft("/summarize "))
        #expect(envelope.request(for: sceneB, attachment: attachment, currentVisit: initial,
            currentBridge: bridge, currentStorage: stamp) == nil)
        #expect(envelope.request(for: nil, attachment: attachment, currentVisit: initial,
            currentBridge: bridge, currentStorage: stamp) == nil)
        #expect(envelope.request(for: sceneA, attachment: UUID(), currentVisit: initial,
            currentBridge: bridge, currentStorage: stamp) == nil)
        #expect(envelope.request(for: sceneA, attachment: attachment, currentVisit: returned,
            currentBridge: bridge, currentStorage: stamp) == nil)
        #expect(envelope.request(for: sceneA, attachment: attachment, currentVisit: anotherProject,
            currentBridge: bridge, currentStorage: stamp) == nil)
        #expect(envelope.request(for: sceneA, attachment: attachment, currentVisit: initial,
            currentBridge: otherBridge, currentStorage: stamp) == nil)
        #expect(envelope.request(for: sceneA, attachment: attachment, currentVisit: initial,
            currentBridge: bridge, currentStorage: foreignStamp) == nil)
    }
}

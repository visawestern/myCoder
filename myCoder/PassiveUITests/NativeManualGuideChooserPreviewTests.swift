import AppKit
import Foundation
import Observation
import class SQLite.Connection
import SQLite3
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Mounted manual local guide chooser", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_MANUAL_GUIDE_CHOOSER"] == "1"))
struct NativeManualGuideChooserPreviewTests {
    @Test("Actual Read, Prepare and Add controls require the exact preview and alter only the explicit editable fixture draft")
    func mountedStableOwner() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sentinel = ChatSession.standaloneProjectKey
        try db.insertSession(id: "manual-fixture-chat", projectId: sentinel, title: "Synthetic local chat", directory: sentinel)
        try db.setSessionDraft(sessionId: "manual-fixture-chat", text: "Original draft", attachmentsJSON: "Original attachments")
        let text = "Synthetic literal text e\u{301}.\n[example](https://example.invalid)"
        let bytes = Data(text.utf8)
        let guide = VersionedSkillImportEdition(guideID: "synthetic-mounted-guide", versionLabel: "v1",
            sourceOrigin: "synthetic", sourceLocator: "local:mounted-fixture", sourceRevision: "synthetic-r1",
            licenseID: "MIT", licenseNotice: "Synthetic notice", authorDeclared: "Synthetic author",
            name: "Synthetic reference", summary: "Inert metadata", category: "synthetic", tags: [], stack: nil,
            declaredRequirements: nil, content: .reviewedBody(markdownUTF8: bytes,
                expectedSHA256: VersionedSkillCatalogIdentity.digest(bytes)), head: .ifAbsent)
        let imported = try db.importReviewedSkillEditions([guide], expectedGeneration: generation)
        let edition = try #require(imported.first)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let beforeWrites = sql.totalChanges
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-manual-preview"))
        let sceneID = UUID(), feedVisit = UUID()
        let backendVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let selected = WorkspaceSceneSelectionScope(projectID: nil, projectPath: nil,
            chatID: "manual-fixture-chat", chatDirectory: sentinel)
        let backend = WorkspaceSceneSelectionSnapshot(scope: selected, projectTitle: nil, chatTitle: "Synthetic local chat")
        let backing = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let panel = WorkspacePanelVisibilityPresentation(ownerID: sceneID, primaryBacking: backing)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge, initial: backend)
        let rootState = MountedRootState()
        let control = CapturedControls()
        let appearance = SkillCatalogReferencePalette(textPrimary: .black, textSecondary: .gray,
            textMuted: .gray, surface: .white, border: .gray)
        let fixture = ManualGuideChooserNativeFixture(palette: appearance,
            previewControl: { id, revision, action in control.preview = (id, revision, action) },
            prepareControl: { id, action in control.prepare = (id, action) },
            preparedGeometry: { id, size in control.prepared = (id, size) },
            addControl: { id, action in control.add = (id, action) })
        let currentOwner: @MainActor () -> ComposerCommandPresentationOwner? = {
            ComposerCommandPresentationOwner.capture(sceneID: sceneID, scene: selection, panel: panel,
                backend: backend, backendVisit: backendVisit, feedVisitID: feedVisit, bridge: bridge, feedBridge: bridge)
        }
        let root = MountedRoot(state: rootState, panel: panel, selection: selection, currentOwner: currentOwner, fixture: fixture)
        let frame = NSRect(x: (screens.map(\.frame.minX).min() ?? 0) - 20_000,
                           y: (screens.map(\.frame.minY).min() ?? 0) - 20_000, width: 800, height: 1080)
        let previousKey = NSApp.keyWindow
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: root)
        window.setFrameOrigin(frame.origin)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
        window.orderBack(nil)
        try #require(window.alphaValue == 0 && !window.isKeyWindow && !window.isMainWindow
            && NSApp.keyWindow === previousKey && screens.allSatisfy { !$0.frame.intersects(window.frame) })
        try await wait("native scene attachment", window) { currentOwner() != nil }
        let owner = try #require(currentOwner())
        let scope = try #require(ManualGuideChatPreviewScope(sessionID: owner.scope.chatID,
            projectID: owner.scope.projectID, projectRoot: owner.scope.projectPath, sessionDirectory: owner.scope.chatDirectory))
        let captured = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: owner.storage)
        let receipt = try #require(captured)
        rootState.draftText = "Original draft"
        let initialTarget = try #require(rootState.draftTarget(sessionID: "manual-fixture-chat"))
        let chooser = try #require(ManualGuideChooserSession(owner: owner, receipt: receipt, database: db,
            chatTitle: "Synthetic local chat", language: .english, draftTarget: initialTarget))
        rootState.owner = owner
        rootState.chooser = chooser
        try await wait("actual preview button", window) {
            chooser.browser.pageStatus == .ready && control.preview?.id == edition.editionID
        }
        let preview = try #require(control.preview)
        #expect(chooser.browser.bodies.isEmpty && chooser.preparedText == nil)
        preview.action.trigger()
        try await wait("actual prepare button after literal body disclosure", window) {
            guard let shown = chooser.browser.manualPreview else { return false }
            return shown.body.edition.editionID == edition.editionID && control.prepare?.id == shown.id
        }
        let prepare = try #require(control.prepare)
        prepare.action.trigger()
        try await wait("visible geometry of prepared literal", window) {
            guard let presented = control.prepared else { return false }
            return chooser.preparedText != nil && presented.id == prepare.id
                && control.add?.id == prepare.id && presented.size.width > 0 && presented.size.height > 0
        }
        let literal = try #require(chooser.preparedText)
        #expect(literal.contains("Synthetic notice") && literal.contains("synthetic-r1"))
        #expect(literal.utf8.suffix(text.utf8.count).elementsEqual(text.utf8))
        let draft = try db.getSessionDraft(sessionId: "manual-fixture-chat")
        #expect(draft.text == "Original draft" && draft.attachmentsJSON == "Original attachments")
        #expect(sql.totalChanges == beforeWrites)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        #expect(rootState.draftText == "Original draft") // Preview/Prepare did not insert.
        let add = try #require(control.add)
        add.action.trigger()
        #expect(rootState.draftText.utf8.elementsEqual(("Original draft\n\n" + literal).utf8))
        #expect(rootState.applied == 1 && chooser.preparedText == nil)
        add.action.trigger()
        #expect(rootState.applied == 1)
        #expect(sql.totalChanges == beforeWrites)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        rootState.chooser = nil
        try await wait("chooser unmounted and retired", window) { chooser.browser.pageStatus == .idle }
        preview.action.trigger()
        prepare.action.trigger()
        add.action.trigger()
        #expect(rootState.applied == 1)
        #expect(chooser.preparedText == nil && chooser.browser.page == nil && !chooser.preparing)
        #expect(NSApp.keyWindow === previousKey && window.alphaValue == 0 && !window.isKeyWindow)
    }

    @Test("Actual mounted task search button shows only exact local metadata, with body and draft reads denied")
    func mountedTaskMetadataOnly() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sentinel = ChatSession.standaloneProjectKey
        let chat = "synthetic-task-metadata-chat"
        try db.insertSession(id: chat, projectId: sentinel, title: "Synthetic", directory: sentinel)
        try db.setSessionDraft(sessionId: chat, text: "Original draft", attachmentsJSON: "Original attachments")
        let bytes = Data("SYNTHETIC_BODY_DO_NOT_READ".utf8)
        let source = VersionedSkillImportEdition(guideID: "task-cursor", versionLabel: "v1",
            sourceOrigin: "synthetic", sourceLocator: "fixture/task-cursor.md", sourceRevision: "synthetic-r1",
            licenseID: "MIT", licenseNotice: "Synthetic notice", name: "Cursor pagination", summary: "Cursor pagination",
            category: "synthetic", tags: ["cursor", "pagination"], stack: ["swift"], declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: VersionedSkillCatalogIdentity.digest(bytes)),
            head: .ifAbsent)
        let imported = try db.importReviewedSkillEditions([source], expectedGeneration: generation)
        let edition = try #require(imported.first)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let beforeWrites = sql.totalChanges
        let authorizer = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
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
        try #require(authorizer == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        // Verify the fixture actually refuses the two real SQLite draft columns.
        #expect(throws: (any Error).self) { try sql.scalar("SELECT draft_text FROM main.sessions LIMIT 1") }
        #expect(throws: (any Error).self) { try sql.scalar("SELECT draft_attachments FROM main.sessions LIMIT 1") }

        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-task-metadata"))
        let sceneID = UUID(), feedVisit = UUID()
        let backendVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let selected = WorkspaceSceneSelectionScope(projectID: nil, projectPath: nil, chatID: chat,
                                                     chatDirectory: sentinel)
        let backend = WorkspaceSceneSelectionSnapshot(scope: selected, projectTitle: nil, chatTitle: "Synthetic")
        let panel = WorkspacePanelVisibilityPresentation(ownerID: sceneID)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge, initial: backend)
        let rootState = MountedRootState()
        let control = CapturedControls()
        let appearance = SkillCatalogReferencePalette(textPrimary: .black, textSecondary: .gray,
            textMuted: .gray, surface: .white, border: .gray)
        let fixture = ManualGuideChooserNativeFixture(palette: appearance, previewControl: { _, _, _ in },
            prepareControl: { _, _ in }, preparedGeometry: { _, _ in },
            taskMetadataControl: { enabled, action in control.taskSearch = (enabled, action) },
            taskMetadataGeometry: { id, size in control.taskResult = (id, size) })
        let currentOwner: @MainActor () -> ComposerCommandPresentationOwner? = {
            ComposerCommandPresentationOwner.capture(sceneID: sceneID, scene: selection, panel: panel,
                backend: backend, backendVisit: backendVisit, feedVisitID: feedVisit, bridge: bridge, feedBridge: bridge)
        }
        let root = MountedRoot(state: rootState, panel: panel, selection: selection, currentOwner: currentOwner, fixture: fixture)
        let frame = NSRect(x: (screens.map(\.frame.minX).min() ?? 0) - 20_000,
                           y: (screens.map(\.frame.minY).min() ?? 0) - 20_000, width: 800, height: 1080)
        let previousKey = NSApp.keyWindow
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: root)
        window.setFrameOrigin(frame.origin)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
        window.orderBack(nil)
        try #require(window.alphaValue == 0 && !window.isKeyWindow && !window.isMainWindow
            && NSApp.keyWindow === previousKey)
        try await wait("task metadata scene attached", window) { currentOwner() != nil }
        let owner = try #require(currentOwner())
        let scope = try #require(ManualGuideChatPreviewScope(sessionID: chat, projectID: nil,
            projectRoot: nil, sessionDirectory: sentinel))
        let captured = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: owner.storage)
        let receipt = try #require(captured)
        let chooser = try #require(ManualGuideChooserSession(owner: owner, receipt: receipt, database: db,
            chatTitle: "Synthetic", language: .english))
        rootState.owner = owner
        rootState.chooser = chooser
        try await wait("disabled real task metadata button", window) {
            control.taskSearch?.enabled == false && chooser.browser.pageStatus == .ready
        }
        chooser.browser.edit(\.text, to: "cursor pagination")
        chooser.editTaskStack("swift")
        try await wait("enabled real task metadata button", window) { control.taskSearch?.enabled == true }
        #expect(chooser.taskMetadataStatus == .idle)
        let button = try #require(control.taskSearch)
        button.action.trigger()
        try await wait("mounted metadata card", window) {
            guard let card = control.taskResult else { return false }
            return chooser.taskMetadataStatus == .ready && card.id == edition.editionID
                && card.size.width > 0 && card.size.height > 0
        }
        let result = try #require(chooser.displayedTaskMetadata(currentOwner: currentOwner()))
        #expect(result.map(\.edition.editionID) == [edition.editionID])
        #expect(result.first?.edition.sourceRevision == "synthetic-r1")
        #expect(result.first?.edition.sourceLocator == "fixture/task-cursor.md")
        #expect(result.first?.matchedTopics.map(\.token) == ["cursor", "pagination"])
        #expect(chooser.browser.bodies.isEmpty && chooser.preparedText == nil)
        #expect(sql.totalChanges == beforeWrites)
        rootState.chooser = nil
        try await wait("task metadata chooser retired", window) {
            chooser.taskMetadataStatus == .idle && chooser.browser.pageStatus == .idle
        }
        button.action.trigger()
        #expect(chooser.displayedTaskMetadata(currentOwner: currentOwner()) == nil)
        #expect(sql.totalChanges == beforeWrites && NSApp.keyWindow === previousKey && !window.isKeyWindow)
        _ = sqlite3_set_authorizer(sql.handle, nil, nil)
        let draft = try db.getSessionDraft(sessionId: chat)
        #expect(draft.text == "Original draft" && draft.attachmentsJSON == "Original attachments")
    }

    @MainActor @Observable
    fileprivate final class MountedRootState {
        var owner: ComposerCommandPresentationOwner?
        var chooser: ManualGuideChooserSession?
        var draftText = ""
        let draftRevision = UUID()
        var applied = 0

        func draftTarget(sessionID: String) -> ManualGuideDraftTarget? {
            guard let contents = ManualGuideDraftContents(text: draftText, files: [], images: []) else { return nil }
            return .init(sessionID: sessionID, revision: draftRevision, contents: contents)
        }
    }

    @MainActor
    private final class CapturedControls {
        var preview: (id: Int64, revision: UUID, action: PrimitiveButtonStyleConfiguration)?
        var prepare: (id: UUID, action: PrimitiveButtonStyleConfiguration)?
        var prepared: (id: UUID, size: CGSize)?
        var add: (id: UUID, action: PrimitiveButtonStyleConfiguration)?
        var taskSearch: (enabled: Bool, action: PrimitiveButtonStyleConfiguration)?
        var taskResult: (id: Int64, size: CGSize)?
    }

    @MainActor
    private struct MountedRoot: View {
        let state: MountedRootState
        let panel: WorkspacePanelVisibilityPresentation
        let selection: WorkspaceSceneSelectionPresentation
        let currentOwner: @MainActor () -> ComposerCommandPresentationOwner?
        let fixture: ManualGuideChooserNativeFixture
        var body: some View {
            ZStack {
                Color.clear
                if let chooser = state.chooser {
                    ManualGuideChooserView(session: chooser, currentOwner: currentOwner,
                        canDisplayPrepared: { panel.livePresentationID == state.owner?.attachmentID
                            && (panel.isPrimaryBacked || selection.selection?.visitID == state.owner?.localVisitID) },
                        fixture: fixture,
                        appendPrepared: { previewID in
                            guard let session = state.owner?.scope.chatID else { return false }
                            return chooser.appendPrepared(previewID: previewID, currentOwner: currentOwner,
                                currentDraft: { state.draftTarget(sessionID: session) }, apply: { owner, target, text, _ in
                                    guard currentOwner() == owner, let current = state.draftTarget(sessionID: session),
                                          target.matches(current) else { return false }
                                    state.draftText = text
                                    state.applied += 1
                                    return true
                                })
                        })
                }
            }
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.interfaceFontScale, 1)
            .background { WorkspacePanelVisibilityWindowAttachment(owner: panel, selection: selection)
                .frame(width: 0, height: 0).allowsHitTesting(false) }
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func wait(_ phase: String, _ window: NSWindow, until ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if ready() { return }
        } while ContinuousClock.now < end
        try #require(ready(), "Manual guide chooser: \(phase)")
    }
}

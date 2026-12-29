import AppKit
import Foundation
import Observation
import class SQLite.Connection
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
    @Test("Actual Read and Prepare controls on a non-key synthetic scene show literal text and leave its draft unchanged")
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
        let panel = WorkspacePanelVisibilityPresentation(ownerID: sceneID)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge, initial: backend)
        let rootState = MountedRootState()
        let control = CapturedControls()
        let appearance = SkillCatalogReferencePalette(textPrimary: .black, textSecondary: .gray,
            textMuted: .gray, surface: .white, border: .gray)
        let fixture = ManualGuideChooserNativeFixture(palette: appearance,
            previewControl: { id, revision, action in control.preview = (id, revision, action) },
            prepareControl: { id, action in control.prepare = (id, action) },
            preparedGeometry: { id, size in control.prepared = (id, size) })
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
        let chooser = try #require(ManualGuideChooserSession(owner: owner, receipt: receipt, database: db,
                                                               chatTitle: "Synthetic local chat", language: .english))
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
                && presented.size.width > 0 && presented.size.height > 0
        }
        let literal = try #require(chooser.preparedText)
        #expect(literal.contains("Synthetic notice") && literal.contains("synthetic-r1"))
        #expect(literal.utf8.suffix(text.utf8.count).elementsEqual(text.utf8))
        let draft = try db.getSessionDraft(sessionId: "manual-fixture-chat")
        #expect(draft.text == "Original draft" && draft.attachmentsJSON == "Original attachments")
        #expect(sql.totalChanges == beforeWrites)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        rootState.chooser = nil
        try await wait("chooser unmounted and retired", window) { chooser.browser.pageStatus == .idle }
        preview.action.trigger()
        prepare.action.trigger()
        #expect(chooser.preparedText == nil && chooser.browser.page == nil && !chooser.preparing)
        #expect(NSApp.keyWindow === previousKey && window.alphaValue == 0 && !window.isKeyWindow)
    }

    @MainActor @Observable
    fileprivate final class MountedRootState {
        var owner: ComposerCommandPresentationOwner?
        var chooser: ManualGuideChooserSession?
    }

    @MainActor
    private final class CapturedControls {
        var preview: (id: Int64, revision: UUID, action: PrimitiveButtonStyleConfiguration)?
        var prepare: (id: UUID, action: PrimitiveButtonStyleConfiguration)?
        var prepared: (id: UUID, size: CGSize)?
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
                            && selection.selection?.visitID == state.owner?.localVisitID }, fixture: fixture)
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

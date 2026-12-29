import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import class SQLite.Connection
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Mounted manual guide composer launcher", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_MANUAL_GUIDE_CHOOSER"] == "1"))
struct NativeManualGuideLauncherTests {
    @Test("Actual launcher opens only a read-only chooser for its current native mount and feed visit")
    func actualButtonNoSheet() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sentinel = ChatSession.standaloneProjectKey
        let ownID = "synthetic-launcher-own", otherID = "synthetic-launcher-other"
        try db.insertSession(id: ownID, projectId: sentinel, title: "Synthetic own chat", directory: sentinel)
        try db.insertSession(id: otherID, projectId: sentinel, title: "Synthetic other chat", directory: sentinel)
        try db.setSessionDraft(sessionId: ownID, text: "Own literal draft", attachmentsJSON: "Own attachments")
        try db.setSessionDraft(sessionId: otherID, text: "Other literal draft", attachmentsJSON: "Other attachments")
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let beforeWrites = sql.totalChanges
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-manual-launcher"))
        let feed = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        feed.currentSessionID = ownID
        let sceneID = UUID()
        let backendVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let selected = WorkspaceSceneSelectionScope(projectID: sentinel, projectPath: sentinel,
                                                     chatID: ownID, chatDirectory: sentinel)
        let backend = WorkspaceSceneSelectionSnapshot(scope: selected, projectTitle: "Synthetic Chats", chatTitle: "Synthetic own chat")
        let panel = WorkspacePanelVisibilityPresentation(ownerID: sceneID)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge, initial: backend)
        let controls = ObservedLauncher()
        let fixture = ManualGuideLauncherNativeFixture(button: { mount, visit, action in
            controls.button = (mount, visit, action)
        }, admitted: { controls.admitted.append($0) }, opened: { controls.opened.append($0) })
        let rootState = MountedRootState()
        let root = MountedRoot(state: rootState, feed: feed, bridge: bridge, panel: panel, selection: selection,
                               backend: backend, backendVisit: backendVisit, sceneID: sceneID, fixture: fixture)
        let frame = NSRect(x: (screens.map(\.frame.minX).min() ?? 0) - 20_000,
                           y: (screens.map(\.frame.minY).min() ?? 0) - 20_000, width: 700, height: 380)
        let previousKey = NSApp.keyWindow
        let previousSheets = Set(NSApp.windows.flatMap { $0.sheets }.map { ObjectIdentifier($0) })
        let window = LauncherFixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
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
        try await wait("real launcher enabled on exact native attachment", window) {
            controls.button?.mount != nil && controls.button?.visit.eligible == true && root.owner() != nil
        }
        let firstButton = try #require(controls.button)
        let firstMount = try #require(firstButton.mount)
        let firstOwner = try #require(root.owner())
        firstButton.action.trigger()
        #expect(controls.admitted == [firstMount])
        try await wait("actual launcher completes", window) { controls.opened.count == 1 }
        let first = try #require(controls.opened.first)
        #expect(first.allowsInteraction(currentOwner: firstOwner))
        #expect(first.chatTitle == "Synthetic own chat" && first.language == .english)
        #expect(first.browser.pageStatus == .idle && first.browser.bodies.isEmpty && first.preparedText == nil)

        // Remount the launcher under the same actual native attachment and
        // feed visit: an old Button cannot borrow a new mount nonce.
        rootState.shown = false
        try await wait("old launcher and chooser retired", window) { !first.allowsInteraction(currentOwner: firstOwner) }
        rootState.shown = true
        try await wait("new real mount under unchanged owner", window) {
            controls.button?.mount != nil && controls.button?.mount != firstButton.mount
                && controls.button?.visit == firstButton.visit
                && root.owner() == firstOwner
        }
        let secondButton = try #require(controls.button)
        let secondMount = try #require(secondButton.mount)
        firstButton.action.trigger()
        #expect(controls.admitted == [firstMount] && controls.opened.count == 1)
        secondButton.action.trigger()
        #expect(controls.admitted == [firstMount, secondMount])
        try await wait("fresh launcher completes", window) { controls.opened.count == 2 }
        let second = try #require(controls.opened.last)
        #expect(second.id != first.id && second.allowsInteraction(currentOwner: firstOwner))
        // A genuine MessageStore feed visit changes on A -> B -> A.
        feed.currentSessionID = otherID
        feed.currentSessionID = ownID
        try await wait("returned feed visit revokes chooser", window) { !second.allowsInteraction(currentOwner: firstOwner) }
        #expect(root.owner() != firstOwner && second.preparedText == nil)
        #expect(second.browser.pageStatus == .idle && controls.opened.count == 2)
        secondButton.action.trigger()
        #expect(controls.admitted == [firstMount, secondMount])
        let ownDraft = try db.getSessionDraft(sessionId: ownID)
        let otherDraft = try db.getSessionDraft(sessionId: otherID)
        #expect(ownDraft.text == "Own literal draft" && ownDraft.attachmentsJSON == "Own attachments")
        #expect(otherDraft.text == "Other literal draft" && otherDraft.attachmentsJSON == "Other attachments")
        #expect(sql.totalChanges == beforeWrites)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(window.sheets.isEmpty && NSApp.keyWindow === previousKey)
        let afterSheets = Set(NSApp.windows.flatMap { $0.sheets }.map { ObjectIdentifier($0) })
        #expect(afterSheets == previousSheets)
    }

    @MainActor @Observable
    fileprivate final class MountedRootState { var shown = true }

    @MainActor
    private final class ObservedLauncher {
        var button: (mount: UUID?, visit: ManualGuideComposerVisit, action: PrimitiveButtonStyleConfiguration)?
        var admitted: [UUID] = []
        var opened: [ManualGuideChooserSession] = []
    }

    @MainActor
    private struct MountedRoot: View {
        let state: MountedRootState
        @ObservedObject var feed: MessageStore
        let bridge: DatabaseBridge
        let panel: WorkspacePanelVisibilityPresentation
        let selection: WorkspaceSceneSelectionPresentation
        let backend: WorkspaceSceneSelectionSnapshot
        let backendVisit: WorkspaceSceneBackendVisit
        let sceneID: UUID
        let fixture: ManualGuideLauncherNativeFixture

        private func visit() -> ManualGuideComposerVisit {
            .init(scene: sceneID, attachment: panel.livePresentationID, primary: panel.isPrimaryBacked,
                localSceneVisit: selection.selection?.visitID, localSceneScope: selection.selection?.snapshot.scope,
                backend: backendVisit, feed: feed.partsHydrationVisitID, bridge: ObjectIdentifier(bridge),
                generation: bridge.db.startupReadReceipt, session: feed.currentSessionID.map { Data($0.utf8) },
                eligible: panel.livePresentationID != nil && WorkspaceSceneSelectionScope.sameBytes(feed.currentSessionID, backend.scope.chatID),
                language: .english)
        }

        func owner() -> ComposerCommandPresentationOwner? {
            guard visit().eligible else { return nil }
            return ComposerCommandPresentationOwner.capture(sceneID: sceneID, scene: selection, panel: panel,
                backend: backend, backendVisit: backendVisit, feedVisitID: feed.partsHydrationVisitID,
                bridge: bridge, feedBridge: feed.dbBridge as? DatabaseBridge)
        }

        var body: some View {
            ZStack {
                Color.clear
                if state.shown {
                    ManualGuideComposerLauncher(visit: visit(), database: bridge.db,
                        chatTitle: "Synthetic own chat", language: .english, currentOwner: { owner() },
                        currentVisit: { visit() }, fixture: fixture)
                }
            }
            .background { WorkspacePanelVisibilityWindowAttachment(owner: panel, selection: selection)
                .frame(width: 0, height: 0).allowsHitTesting(false) }
        }
    }

    private final class LauncherFixtureWindow: NSWindow {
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
        try #require(ready(), "Manual guide launcher: \(phase)")
    }
}

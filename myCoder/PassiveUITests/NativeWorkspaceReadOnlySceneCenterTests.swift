import AppKit
import Foundation
import SwiftUI
import Testing
import SQLite
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
import MyCoderUI

/// Mounts the actual ordinary mismatch-center component with the same native
/// panel attachment as production, but no AppState, active MessageStore,
/// provider, command dispatcher, defaults or user filesystem.
@MainActor
@Suite("Mounted ordinary read-only scene center", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspaceReadOnlySceneCenterTests {
    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class CapturedControls {
        struct Control {
            let id: UUID
            let configuration: PrimitiveButtonStyleConfiguration
            let enabled: Bool
        }

        var current: [UUID: Control] = [:]
        var soleEnabled: Control? {
            let enabled = current.values.filter(\.enabled)
            return enabled.count == 1 ? enabled.first : nil
        }
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let controls: CapturedControls

        func makeBody(configuration: Configuration) -> some SwiftUI.View {
            CapturedControl(configuration: configuration, controls: controls)
        }
    }

    private struct CapturedControl: SwiftUI.View {
        let configuration: PrimitiveButtonStyleConfiguration
        let controls: CapturedControls
        @Environment(\.isEnabled) private var isEnabled
        @State private var id = UUID()

        var body: some SwiftUI.View {
            configuration.label
                .onAppear { record(isEnabled) }
                .onChange(of: isEnabled) { _, value in record(value) }
                .onDisappear { _ = controls.current.removeValue(forKey: id) }
        }

        private func record(_ enabled: Bool) {
            controls.current[id] = .init(id: id, configuration: configuration, enabled: enabled)
        }
    }

    private struct CenterMount: SwiftUI.View {
        let selection: WorkspaceSceneSelectionPresentation
        let panel: WorkspacePanelVisibilityPresentation
        let history: WorkspacePassiveVisualHistoryPresentation
        let bridge: DatabaseBridge
        let backend: WorkspaceSceneSelectionSnapshot
        var controls: CapturedControls? = nil

        var body: some SwiftUI.View {
            let center = WorkspaceReadOnlySceneCenter(selectionOwner: selection, panelOwner: panel, historyOwner: history,
                sceneID: panel.ownerID, bridge: bridge,
                snapshot: selection.displayed(backend: backend, isPrimary: false), language: .english)
                .background {
                    WorkspacePanelVisibilityWindowAttachment(owner: panel)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            if let controls {
                center.buttonStyle(CaptureStyle(controls: controls))
            } else {
                center
            }
        }
    }

    /// Receives the actual scene owners from the production modifier. This
    /// fixture adds only existing passive sidebar controls and the saved center.
    @MainActor
    private struct ScopedCenterMount: SwiftUI.View {
        @Environment(WorkspaceSceneSelectionPresentation.self) private var selection
        @Environment(WorkspacePanelVisibilityPresentation.self) private var panel
        @Environment(WorkspacePassiveVisualHistoryPresentation.self) private var history
        @Environment(\.passiveTextPoolOwnerID) private var sceneID

        let bridge: DatabaseBridge
        let backend: WorkspaceSceneSelectionSnapshot
        let first: (workspace: Workspace, chat: ChatSession)
        let second: (workspace: Workspace, chat: ChatSession)
        let capture: ScopedCenterCapture

        private struct ButtonLifetime: Hashable {
            let nativeID: UUID
            let visitID: UUID?
        }

        var body: some SwiftUI.View {
            if let sceneID {
                let local = WorkspaceSidebarLocalSelection(holder: selection, panel: panel,
                                                          sceneID: sceneID, bridge: bridge, backend: backend)
                let target = local.isChatSelected(first.chat, workspace: first.workspace) ? second : first
                VStack(spacing: 0) {
                    if let nativeID = panel.livePresentationID {
                        WorkspaceSidebarSelectionButton(selection: local.chatAction(target.chat, workspace: target.workspace)) {
                            Text(target.chat.title)
                        }
                        .buttonStyle(CaptureStyle(controls: capture.switches))
                        .id(ButtonLifetime(nativeID: nativeID, visitID: selection.selection?.visitID))
                    }
                    WorkspaceReadOnlySceneCenter(selectionOwner: selection, panelOwner: panel, historyOwner: history,
                        sceneID: sceneID, bridge: bridge, snapshot: local.displayed, language: .english)
                }
                .onAppear {
                    capture.selectedOwners = (selection, panel, history, sceneID)
                }
            }
        }
    }

    @MainActor
    private final class ScopedCenterCapture {
        let switches = CapturedControls()
        var selectedOwners: (selection: WorkspaceSceneSelectionPresentation,
                             panel: WorkspacePanelVisibilityPresentation,
                             history: WorkspacePassiveVisualHistoryPresentation, sceneID: UUID)?
    }

    @Test("Actual workspace host scopes bind sidebar and saved center to the same independent native scene")
    func separateMountedReadOnlyCenters() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let rootA = "/synthetic/read-only-center/project-a"
        let rootB = "/synthetic/read-only-center/project-b"
        let chatA = "chat-\u{00E9}"
        let chatB = chatA.decomposedStringWithCanonicalMapping
        try #require(chatA == chatB && !chatA.utf8.elementsEqual(chatB.utf8))
        try seed(db, project: "project-a", path: rootA, chat: chatA, prefix: "first")
        try seed(db, project: "project-b", path: rootB, chat: chatB, prefix: "second")
        try sql.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: rootA))
        let backend = WorkspaceSceneSelectionSnapshot(
            scope: .init(projectID: nil, projectPath: nil, chatID: nil, chatDirectory: nil),
            projectTitle: nil, chatTitle: nil)
        let snapshotA = snapshot(project: "project-a", path: rootA, chat: chatA, title: "First")
        let snapshotB = snapshot(project: "project-b", path: rootB, chat: chatB, title: "Second")
        let choiceA = (workspace: Workspace(id: "project-a", name: "First project", path: rootA),
                       chat: ChatSession(id: chatA, title: "First saved chat", directory: rootA))
        let choiceB = (workspace: Workspace(id: "project-b", name: "Second project", path: rootB),
                       chat: ChatSession(id: chatB, title: "Second saved chat", directory: rootB))
        let captureA = ScopedCenterCapture(), captureB = ScopedCenterCapture()
        let first = mount(ScopedCenterMount(bridge: bridge, backend: backend, first: choiceA, second: choiceB,
                                            capture: captureA)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, initialSelection: snapshotA)), offset: 0)
        let second = mount(ScopedCenterMount(bridge: bridge, backend: backend, first: choiceA, second: choiceB,
                                             capture: captureB)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, initialSelection: snapshotB)), offset: 640)
        defer {
            close(first)
            close(second)
        }
        try await wait([first, second]) { captureA.selectedOwners != nil && captureB.selectedOwners != nil }
        let ownersA = try #require(captureA.selectedOwners), ownersB = try #require(captureB.selectedOwners)
        let (a, panelA, historyA, sceneA) = ownersA
        let (b, panelB, historyB, sceneB) = ownersB
        #expect(sceneA == a.ownerID && sceneA == panelA.ownerID && sceneA == historyA.ownerID)
        #expect(sceneB == b.ownerID && sceneB == panelB.ownerID && sceneB == historyB.ownerID)
        #expect(sceneA != sceneB && a !== b && panelA !== panelB && historyA !== historyB)
        #expect(!a.allowsActiveBackend(backend: backend, sceneID: sceneA, bridge: bridge, isPrimary: panelA.isPrimaryBacked))
        #expect(!b.allowsActiveBackend(backend: backend, sceneID: sceneB, bridge: bridge, isPrimary: panelB.isPrimaryBacked))
        let firstIDs = identifiers(prefix: "first")
        let secondIDs = identifiers(prefix: "second")
        let initialA = try await waitForRows(first, history: historyA, chat: chatA, root: rootA, expected: firstIDs)
        let initialB = try await waitForRows(second, history: historyB, chat: chatB, root: rootB, expected: secondIDs)
        #expect(initialA.scope.owner.windowID == panelA.ownerID && initialB.scope.owner.windowID == panelB.ownerID)

        // The real sidebar button must update only the matching mounted center.
        try await wait([first, second]) { captureA.switches.soleEnabled != nil && captureB.switches.soleEnabled != nil }
        let staleAButton = try #require(captureA.switches.soleEnabled)
        let switchToA = try #require(captureB.switches.soleEnabled)
        switchToA.configuration.trigger()
        let switchedB = try await waitForRows(second, history: historyB, chat: chatA, root: rootA, expected: firstIDs)
        #expect(switchedB.selectionID != initialB.selectionID)
        #expect(switchedB.scope.owner.windowID == panelB.ownerID)
        #expect(historyA.isCurrent(initialA, sceneID: panelA.ownerID, bridge: bridge))
        #expect(visibleRowsMatch(first, scope: initialA.scope, expected: firstIDs))

        try await wait([second]) {
            guard let control = captureB.switches.soleEnabled else { return false }
            return control.id != switchToA.id
        }
        let switchToB = try #require(captureB.switches.soleEnabled)
        switchToB.configuration.trigger()
        let returnedB = try await waitForRows(second, history: historyB, chat: chatB, root: rootB, expected: secondIDs)
        #expect(returnedB.selectionID != switchedB.selectionID && returnedB.selectionID != initialB.selectionID)
        #expect(!historyB.isCurrent(initialB, sceneID: panelB.ownerID, bridge: bridge))
        let oldToken = try #require(panelB.livePresentationID)
        second.orderOut(nil)
        try await wait([first, second]) { panelB.livePresentationID == nil }
        second.orderBack(nil)
        let reopenedB = try await waitForRows(second, history: historyB, chat: chatB, root: rootB,
                                              expected: secondIDs, replacing: returnedB.selectionID)
        #expect(panelB.livePresentationID != oldToken)
        #expect(reopenedB.scope.owner.displayGeneration != returnedB.scope.owner.displayGeneration)
        #expect(reopenedB.scope.hydrationVisitID == returnedB.scope.hydrationVisitID)
        #expect(historyA.isCurrent(initialA, sceneID: panelA.ownerID, bridge: bridge))

        let visitB = try #require(b.selection)
        let liveB = try #require(panelB.livePresentationID)
        let clipB = try #require(second.contentView.flatMap { previewScroll($0, window: second, scope: reopenedB.scope)?.contentView })
        first.close()
        try await wait([second]) { panelA.livePresentationID == nil }
        staleAButton.configuration.trigger()
        try await layout([second])
        #expect(!first.isVisible && second.isVisible)
        #expect(panelB.livePresentationID == liveB && b.isCurrent(visitB, sceneID: sceneB, bridge: bridge))
        #expect(second.contentView.flatMap { previewScroll($0, window: second, scope: reopenedB.scope)?.contentView } === clipB)
        #expect(historyB.isCurrent(reopenedB, sceneID: panelB.ownerID, bridge: bridge))
        #expect(visibleRowsMatch(second, scope: reopenedB.scope, expected: secondIDs))
        #expect(a.displayed(backend: backend, isPrimary: false).scope == snapshotA.scope)
        #expect(b.displayed(backend: backend, isPrimary: false).scope == snapshotB.scope)
        #expect(try db.countMessages(sessionId: chatA) == 2)
        #expect(try db.countMessages(sessionId: chatB) == 2)
    }

    @Test("Actual read-only center retries a stale saved page only from its current explicit button")
    func explicitRetryAfterSharedWrite() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let rootA = "/synthetic/retry/a", rootB = "/synthetic/retry/b"
        let chatA = "retry-chat", chatB = "retry-peer"
        try db.insertProject(id: "retry-a", name: "Fixture A", path: rootA)
        try db.insertSession(id: chatA, projectId: "retry-a", title: "Saved", directory: rootA)
        try db.insertMessage(id: "retry-question", sessionId: chatA, role: "user", content: "Question")
        for index in 0..<60 {
            try db.insertMessage(id: "retry-answer-\(index)", sessionId: chatA, role: "assistant", content: "Saved \(index)")
        }
        try seed(db, project: "retry-b", path: rootB, chat: chatB, prefix: "peer")
        try sql.execute("UPDATE messages SET created_at = 42")
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: rootA))
        let backend = WorkspaceSceneSelectionSnapshot(
            scope: .init(projectID: nil, projectPath: nil, chatID: nil, chatDirectory: nil),
            projectTitle: nil, chatTitle: nil)
        let snapshotA = snapshot(project: "retry-a", path: rootA, chat: chatA, title: "Retry")
        let snapshotB = snapshot(project: "retry-b", path: rootB, chat: chatB, title: "Peer")
        let panelA = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let panelB = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let a = WorkspaceSceneSelectionPresentation(ownerID: panelA.ownerID, bridge: bridge, initial: snapshotA)
        let b = WorkspaceSceneSelectionPresentation(ownerID: panelB.ownerID, bridge: bridge, initial: snapshotB)
        let historyA = WorkspacePassiveVisualHistoryPresentation(ownerID: panelA.ownerID, bridge: bridge)
        let historyB = WorkspacePassiveVisualHistoryPresentation(ownerID: panelB.ownerID, bridge: bridge)
        let controls = CapturedControls()
        let first = mount(CenterMount(selection: a, panel: panelA, history: historyA, bridge: bridge,
                                      backend: backend, controls: controls), offset: 0)
        let second = mount(CenterMount(selection: b, panel: panelB, history: historyB, bridge: bridge,
                                       backend: backend), offset: 640)
        defer { close(first); close(second) }
        let expectedPeer = identifiers(prefix: "peer")
        let initialB = try await waitForRows(second, history: historyB, chat: chatB, root: rootB, expected: expectedPeer)
        try await waitRetryStage([first, second], "Initial long tail and sole enabled older button") {
            guard let scope = historyA.selection?.scope else { return false }
            return hasVisibleRow(first, scope: scope, id: "retry-answer-0") && controls.soleEnabled != nil
        }
        let initialA = try #require(historyA.selection)
        let localA = try #require(a.selection)
        let firstNative = try #require(panelA.livePresentationID)
        let initialOlder = try #require(controls.soleEnabled)

        // A real external synthetic write invalidates the previous page stamp.
        // There is no automatic read: the unchanged old row stays on screen.
        try appendRetryRow(db, chat: chatA, id: "retry-added-first")
        #expect(db.startupReadReceipt == generation)
        for _ in 0..<4 { try await layout([first, second]) }
        #expect(hasVisibleRow(first, scope: initialA.scope, id: "retry-answer-0"))
        initialOlder.configuration.trigger()
        let retiredRetry = try await unavailableControl(first, controls: controls, replacing: initialOlder.id)
        #expect(historyA.isCurrent(initialA, sceneID: panelA.ownerID, bridge: bridge))
        retiredRetry.configuration.trigger()
        try await waitRetryStage([first, second], "First Retry shows the shifted current tail") {
            hasVisibleRow(first, scope: initialA.scope, id: "retry-answer-1")
                && controls.soleEnabled != nil && controls.soleEnabled?.id != retiredRetry.id
        }
        #expect(!hasVisibleRow(first, scope: initialA.scope, id: "retry-answer-0"))
        try await revealSavedRow(first, scope: initialA.scope, id: "retry-added-first")
        #expect(historyA.selection == initialA && a.selection == localA && panelA.livePresentationID == firstNative)
        #expect(historyB.isCurrent(initialB, sceneID: panelB.ownerID, bridge: bridge))
        #expect(visibleRowsMatch(second, scope: initialB.scope, expected: expectedPeer))

        // A later unavailable phase is a different read. The old real Retry
        // action must not borrow its new permit even with identical scope.
        let laterOlder = try #require(controls.soleEnabled)
        try appendRetryRow(db, chat: chatA, id: "retry-added-second")
        laterOlder.configuration.trigger()
        let freshRetry = try await unavailableControl(first, controls: controls, replacing: laterOlder.id)
        try #require(freshRetry.id != retiredRetry.id)
        retiredRetry.configuration.trigger()
        for _ in 0..<6 { try await layout([first, second]) }
        #expect(rowsInWindow(first).isEmpty && controls.soleEnabled?.id == freshRetry.id)
        freshRetry.configuration.trigger()
        try await waitRetryStage([first, second], "Second current Retry shows the next shifted tail") {
            hasVisibleRow(first, scope: initialA.scope, id: "retry-answer-2")
                && controls.soleEnabled != nil && controls.soleEnabled?.id != freshRetry.id
        }
        try await revealSavedRow(first, scope: initialA.scope, id: "retry-added-second")
        #expect(historyA.selection == initialA && a.selection == localA)
        #expect(!a.allowsActiveBackend(backend: backend, sceneID: panelA.ownerID, bridge: bridge, isPrimary: false))

        // Close while the presently valid Retry is mounted, then invoke
        // its retained configuration. It cannot publish in the closed scene or peer.
        let closingOlder = try #require(controls.soleEnabled)
        try appendRetryRow(db, chat: chatA, id: "retry-added-closed")
        closingOlder.configuration.trigger()
        let closingRetry = try await unavailableControl(first, controls: controls, replacing: closingOlder.id)
        close(first)
        try await waitRetryStage([second], "Closed native owner revoked") { panelA.livePresentationID == nil }
        let afterClose = historyA.selection
        closingRetry.configuration.trigger()
        for _ in 0..<6 { try await layout([second]) }
        #expect(historyA.selection == afterClose)
        #expect(historyB.isCurrent(initialB, sceneID: panelB.ownerID, bridge: bridge))
        #expect(visibleRowsMatch(second, scope: initialB.scope, expected: expectedPeer))
        #expect(b.displayed(backend: backend, isPrimary: false).scope == snapshotB.scope)
        #expect(try db.countMessages(sessionId: chatA) == 64)
        #expect(try db.countMessages(sessionId: chatB) == 2)
    }

    private func appendRetryRow(_ db: DatabaseManager, chat: String, id: String) throws {
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only = OFF")
        try db.insertMessage(id: id, sessionId: chat, role: "assistant", content: "New synthetic saved text")
        try sql.execute("PRAGMA query_only = ON")
    }

    private func rowsInWindow(_ window: NSWindow) -> [PassiveVisualHistoryMountedRowIdentity] {
        guard let content = window.contentView else { return [] }
        return visibleRows(content, window: window)
    }

    private func hasVisibleRow(_ window: NSWindow, scope: PassiveVisualHistoryScope, id: String) -> Bool {
        let rows = rowsInWindow(window)
        return rows.allSatisfy { $0.scope == scope } && rows.contains { $0.messageID == Data(id.utf8) }
    }

    private func unavailableControl(_ window: NSWindow, controls: CapturedControls, replacing old: UUID)
        async throws -> CapturedControls.Control {
        try await waitRetryStage([window], "No old rows and exactly one new enabled unavailable action") {
            rowsInWindow(window).isEmpty && controls.soleEnabled != nil && controls.soleEnabled?.id != old
        }
        return try #require(controls.soleEnabled)
    }

    private func revealSavedRow(_ window: NSWindow, scope: PassiveVisualHistoryScope, id: String) async throws {
        // Deliberate native test movement in this read-only preview only.
        // The lazy document's estimated height can settle as rows mount.
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            if hasVisibleRow(window, scope: scope, id: id) { return }
            if let content = window.contentView, let scroll = previewScroll(content, window: window, scope: scope),
               let document = scroll.documentView {
                let clip = scroll.contentView
                let y = max(0, document.frame.height - clip.bounds.height)
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                scroll.reflectScrolledClipView(clip)
            }
            try await layout([window])
        } while ContinuousClock.now < deadline
        try #require(hasVisibleRow(window, scope: scope, id: id), "Expected exact newly saved row in the preview viewport")
    }

    private func previewScroll(_ view: NSView, window: NSWindow, scope: PassiveVisualHistoryScope) -> NSScrollView? {
        if let marker = view as? NativePassiveVisualHistoryRowMarkerView, marker.window === window,
           marker.identity?.scope == scope, let scroll = marker.enclosingScrollView,
           let document = scroll.documentView, marker.isDescendant(of: document),
           !marker.isHiddenOrHasHiddenAncestor {
            return scroll
        }
        for child in view.subviews {
            if let scroll = previewScroll(child, window: window, scope: scope) { return scroll }
        }
        return nil
    }

    private func waitRetryStage(_ windows: [NSWindow], _ stage: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if predicate() { return }
            try await layout(windows)
        } while ContinuousClock.now < deadline
        try #require(predicate(), "Saved-history Retry stage: \(stage)")
    }

    private func seed(_ db: DatabaseManager, project: String, path: String, chat: String, prefix: String) throws {
        try db.insertProject(id: project, name: prefix, path: path)
        try db.insertSession(id: chat, projectId: project, title: prefix, directory: path)
        try db.insertMessage(id: prefix + "-question", sessionId: chat, role: "user", content: "Fictional question")
        try db.insertMessage(id: prefix + "-answer", sessionId: chat, role: "assistant", content: "Fictional answer")
    }

    private func snapshot(project: String, path: String, chat: String, title: String) -> WorkspaceSceneSelectionSnapshot {
        .init(scope: .init(projectID: project, projectPath: path, chatID: chat, chatDirectory: path),
              projectTitle: title + " project", chatTitle: title + " saved chat")
    }

    private func identifiers(prefix: String) -> Set<Data> {
        Set([Data((prefix + "-question").utf8), Data((prefix + "-answer").utf8)])
    }

    private func mount<V: SwiftUI.View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 580, height: 420)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func waitForRows(_ window: NSWindow, history: WorkspacePassiveVisualHistoryPresentation,
                             chat: String, root: String, expected: Set<Data>,
                             replacing previousSelectionID: UUID? = nil)
        async throws -> WorkspacePassiveVisualHistoryPresentation.Selection {
        var result: WorkspacePassiveVisualHistoryPresentation.Selection?
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            if let selection = history.selection, selection.selectionID != previousSelectionID,
               selection.scope.owner.chatID.utf8.elementsEqual(chat.utf8),
               selection.scope.projectRoot.utf8.elementsEqual(root.utf8),
               visibleRowsMatch(window, scope: selection.scope, expected: expected) {
                result = selection
                break
            }
            try await layout([window])
        } while ContinuousClock.now < deadline
        return try #require(result, "The actual passive center must mount both exact saved rows in its native viewport")
    }

    private func visibleRowsMatch(_ window: NSWindow, scope: PassiveVisualHistoryScope,
                                  expected: Set<Data>) -> Bool {
        guard let content = window.contentView else { return false }
        let rows = visibleRows(content, window: window)
        return rows.count == expected.count && rows.allSatisfy { $0.scope == scope }
            && Set(rows.map(\.messageID)) == expected
    }

    private func visibleRows(_ view: NSView, window: NSWindow) -> [PassiveVisualHistoryMountedRowIdentity] {
        var result: [PassiveVisualHistoryMountedRowIdentity] = []
        if let marker = view as? NativePassiveVisualHistoryRowMarkerView, marker.window === window,
           let identity = marker.identity, let scroll = marker.enclosingScrollView,
           let document = scroll.documentView, marker.isDescendant(of: document),
           !marker.isHiddenOrHasHiddenAncestor {
            let visible = marker.convert(marker.bounds, to: scroll.contentView).intersection(scroll.contentView.bounds)
            if visible.width > 0, visible.height > 0 { result.append(identity) }
        }
        for child in view.subviews {
            result.append(contentsOf: visibleRows(child, window: window))
        }
        return result
    }

    private func wait(_ windows: [NSWindow], until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            if predicate() { return }
            try await layout(windows)
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }

    private func layout(_ windows: [NSWindow]) async throws {
        for window in windows {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(8))
    }
}

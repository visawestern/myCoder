import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
fileprivate struct SceneAdmissionFixture: View {
    let panel: WorkspacePanelVisibilityPresentation
    let selection: WorkspaceSceneSelectionPresentation
    let admission: WorkspaceSceneActionAdmissionRegistry
    let stateOwner: NSObject

    var body: some View {
        Text("Isolated ordinary scene admission fixture")
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: panel, selection: selection,
                    admissionRegistry: admission, stateOwner: stateOwner)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

@MainActor
@Observable
fileprivate final class SceneAdmissionMountSwitch {
    var showsSecond = true
}

@MainActor
fileprivate struct AmbiguousSceneAdmissionFixture: View {
    let first: SceneAdmissionFixture
    let second: SceneAdmissionFixture
    let mountSwitch: SceneAdmissionMountSwitch

    var body: some View {
        VStack {
            first
            if mountSwitch.showsSecond { second }
        }
    }
}

fileprivate final class SceneAdmissionFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Real native passive attachment and actual prepared SQLite source with
/// a fictional process identity. No actual AppState, profile, provider or
/// operation. Production uses the same registry comparison after resolving
/// its existing AppState from the original active window registry.
@MainActor
@Suite("Ordinary scene selection and exact action admission", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspaceSceneSelectionAdmissionTests {
    @Test("Two native scenes keep exact visual selections; only same backend scope admits existing actions")
    func separateNativeSelectionsAndAdmission() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let root = "/synthetic/scene-selection-admission"
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let chatA = "chat-\u{00E9}"
        let chatB = chatA.decomposedStringWithCanonicalMapping
        try #require(chatA == chatB && !chatA.utf8.elementsEqual(chatB.utf8))
        try db.insertProject(id: root, name: "Fixture", path: root)
        for (chat, messageID) in [(chatA, "first-question"), (chatB, "second-question")] {
            try db.insertSession(id: chat, projectId: root, title: "Fixture", directory: root)
            try db.insertMessage(id: messageID, sessionId: chat, role: "user", content: "Fixture question")
        }
        let snapshotA = snapshot(root: root, chat: chatA)
        let snapshotB = snapshot(root: root, chat: chatB)
        #expect(snapshotA.scope != snapshotB.scope)
        let backing = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let panels = WorkspacePanelPresentationRegistry()
        let admission = WorkspaceSceneActionAdmissionRegistry()
        let stateOwner = NSObject()
        let panelA = panels.makeOwner(ownerID: UUID(), primaryBacking: backing)
        let panelB = panels.makeOwner(ownerID: UUID(), primaryBacking: backing)
        let a = WorkspaceSceneSelectionPresentation(ownerID: panelA.ownerID, bridge: bridge, initial: snapshotA)
        let b = WorkspaceSceneSelectionPresentation(ownerID: panelB.ownerID, bridge: bridge, initial: snapshotA)
        let first = mount(SceneAdmissionFixture(panel: panelA, selection: a, admission: admission, stateOwner: stateOwner),
                          offset: 0)
        let second = mount(SceneAdmissionFixture(panel: panelB, selection: b, admission: admission, stateOwner: stateOwner),
                           offset: 440)
        defer {
            close(first)
            close(second)
        }
        try await wait([first, second]) {
            panelA.livePresentationID != nil && panelB.livePresentationID != nil
                && admission.hasWorkspaceAttachment(for: first) && admission.hasWorkspaceAttachment(for: second)
        }
        #expect(panelA.isPrimaryBacked && !panelB.isPrimaryBacked)
        #expect(admission.allowsActiveBackend(for: first, stateOwner: stateOwner, backend: snapshotA, bridge: bridge))
        #expect(admission.allowsActiveBackend(for: second, stateOwner: stateOwner, backend: snapshotA, bridge: bridge))
        #expect(admission.allowsPrimaryPresentation(for: first, stateOwner: stateOwner, backend: snapshotA, bridge: bridge))
        #expect(!admission.allowsPrimaryPresentation(for: second, stateOwner: stateOwner, backend: snapshotA, bridge: bridge))
        #expect(!admission.allowsActiveBackend(for: second, stateOwner: NSObject(), backend: snapshotA, bridge: bridge))
        let foreignBridge = DatabaseBridge(db: DatabaseManager.createInMemory(),
                                           projectHomeDirectory: URL(fileURLWithPath: root))
        #expect(!admission.allowsActiveBackend(for: second, stateOwner: stateOwner,
                                               backend: snapshotA, bridge: foreignBridge))
        #expect(!b.selectLocal(snapshotB, sceneID: panelA.ownerID, bridge: bridge, isPrimary: false))
        #expect(!a.selectLocal(snapshotB, sceneID: panelA.ownerID, bridge: bridge, isPrimary: true))

        let oldB = try #require(b.selection)
        #expect(b.selectLocal(snapshotB, sceneID: panelB.ownerID, bridge: bridge, isPrimary: false))
        let localB = try #require(b.selection)
        #expect(!b.isCurrent(oldB, sceneID: panelB.ownerID, bridge: bridge))
        #expect(b.displayed(backend: snapshotA, isPrimary: false).scope == snapshotB.scope)
        #expect(a.displayed(backend: snapshotA, isPrimary: true).scope == snapshotA.scope)
        #expect(!admission.allowsActiveBackend(for: second, stateOwner: stateOwner, backend: snapshotA, bridge: bridge))
        #expect(admission.allowsActiveBackend(for: first, stateOwner: stateOwner, backend: snapshotA, bridge: bridge))

        // The scene-local scope drives the actual prepared, bounded source;
        // not the global active chat or canonically equivalent sibling.
        let visualScope = try #require(b.visualScope(for: localB, sceneID: panelB.ownerID, bridge: bridge))
        let source = PassiveVisualHistorySource(sceneID: panelB.ownerID, bridge: bridge)
        let readOpening = try source.open(scope: visualScope)
        let opening = try #require(readOpening)
        let readPage = try source.readPage(opening: opening, currentScope: visualScope, direction: .older)
        let page = try #require(readPage)
        #expect(page.rows.map(\.messageID) == ["second-question"])
        let historyOwner = WorkspacePassiveVisualHistoryPresentation(ownerID: panelB.ownerID, bridge: bridge)
        let historySource = try #require(historyOwner.source(sceneID: panelB.ownerID, bridge: bridge))
        let oldScope = try #require(b.visualScope(for: localB, sceneID: panelB.ownerID, bridge: bridge,
                                                 displayGeneration: UUID()))
        let oldSelection = try #require(historyOwner.select(scope: oldScope, sceneID: panelB.ownerID, bridge: bridge))
        let oldRequest = PassiveVisualHistoryRequest(holder: historyOwner, selection: oldSelection,
            source: historySource, bridge: bridge, language: .english)
        let newScope = try #require(b.visualScope(for: localB, sceneID: panelB.ownerID, bridge: bridge,
                                                 displayGeneration: UUID()))
        let newSelection = try #require(historyOwner.select(scope: newScope, sceneID: panelB.ownerID, bridge: bridge))
        #expect(oldScope.owner.chatID == newScope.owner.chatID && oldScope.hydrationVisitID == newScope.hydrationVisitID)
        #expect(oldSelection.selectionID != newSelection.selectionID)
        oldRequest.leave()
        #expect(historyOwner.isCurrent(newSelection, sceneID: panelB.ownerID, bridge: bridge))

        // Same backend scope may admit the existing route; the local scene
        // remains independent when the shared backend moves elsewhere.
        #expect(admission.allowsActiveBackend(for: second, stateOwner: stateOwner, backend: snapshotB, bridge: bridge))
        b.observeBackend(snapshotA, sceneID: panelB.ownerID, bridge: bridge, isPrimary: false)
        #expect(b.displayed(backend: snapshotA, isPrimary: false).scope == snapshotB.scope)
        #expect(b.selectLocal(snapshotA, sceneID: panelB.ownerID, bridge: bridge, isPrimary: false))
        #expect(b.selectLocal(snapshotB, sceneID: panelB.ownerID, bridge: bridge, isPrimary: false))
        #expect(!b.isCurrent(localB, sceneID: panelB.ownerID, bridge: bridge))
        #expect(b.selection?.visitID != localB.visitID)

        let visibleToken = try #require(panelB.livePresentationID)
        second.orderOut(nil)
        try await wait([first]) { panelB.livePresentationID == nil }
        #expect(admission.hasWorkspaceAttachment(for: second))
        #expect(!admission.allowsActiveBackend(for: second, stateOwner: stateOwner, backend: snapshotB, bridge: bridge))
        second.orderBack(nil)
        try await wait([first, second]) { panelB.livePresentationID != nil }
        #expect(panelB.livePresentationID != visibleToken)
        #expect(admission.allowsActiveBackend(for: second, stateOwner: stateOwner, backend: snapshotB, bridge: bridge))
        second.close()
        try await wait([first]) { panelB.livePresentationID == nil }
        #expect(admission.hasWorkspaceAttachment(for: second))
        #expect(!admission.allowsActiveBackend(for: second, stateOwner: stateOwner, backend: snapshotB, bridge: bridge))
        #expect(admission.allowsActiveBackend(for: first, stateOwner: stateOwner, backend: snapshotA, bridge: bridge))
    }

    @Test("Exact backend ownership stamps reject A-to-B-to-A and directory aliases without changing selection revisions")
    func exactBackendOwnershipStamps() {
        let nfc = "/synthetic/project-\u{00E9}"
        let nfd = nfc.decomposedStringWithCanonicalMapping
        #expect(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
        let first = UUID()
        let alias = WorkspaceSceneBackendVisit.projectEpoch(first, oldID: "project", oldPath: nfc,
                                                            newID: "project", newPath: nfd)
        let back = WorkspaceSceneBackendVisit.projectEpoch(alias, oldID: "project", oldPath: nfd,
                                                           newID: "project", newPath: nfc)
        #expect(first != alias && alias != back && first != back)
        #expect(WorkspaceSceneBackendVisit.projectEpoch(back, oldID: "project", oldPath: nfc,
                                                        newID: "project", newPath: nfc) == back)

        let records = SessionRecordsState()
        let a = ChatSession(id: "a", directory: nfc)
        let b = ChatSession(id: "b", directory: nfd)
        records.replaceRows([a, b])
        _ = records.select(a)
        let ownerA = records.ownershipEpoch
        let navigationA = records.selectionEpoch
        records.update(id: "b") { $0.directory = nfc }
        records.update(id: "a") { $0.title = "Renamed" }
        #expect(records.ownershipEpoch == ownerA && records.selectionEpoch == navigationA)
        records.update(id: "a") { $0.directory = nfd }
        let ownerAlias = records.ownershipEpoch
        #expect(ownerAlias != ownerA && records.selectionEpoch == navigationA)
        records.replaceRows([a, b])
        let ownerBack = records.ownershipEpoch
        #expect(ownerBack != ownerAlias && ownerBack != ownerA)
        #expect(records.selectionEpoch == navigationA)
        _ = records.select(b)
        let ownerB = records.ownershipEpoch
        _ = records.select(a)
        #expect(records.ownershipEpoch != ownerB && records.ownershipEpoch != ownerBack)
        #expect(records.selectionEpoch != navigationA)
        let beforeNil = records.ownershipEpoch
        _ = records.select(nil)
        let nilEpoch = records.ownershipEpoch
        _ = records.select(a)
        let afterNil = records.ownershipEpoch
        _ = records.select(nil)
        #expect(beforeNil != nilEpoch && nilEpoch != afterNil && records.ownershipEpoch != nilEpoch)
        #expect(WorkspaceSceneBackendVisit.projectEpoch(back, oldID: nfc, oldPath: "/synthetic",
                                                        newID: nfd, newPath: "/synthetic") != back)
    }

    @Test("Ambiguous simultaneous native attachments fail closed and stale teardown preserves successor")
    func ambiguousAttachmentDenies() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let root = "/synthetic/ambiguous-scene"
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        try db.insertProject(id: root, name: "Fixture", path: root)
        try db.insertSession(id: "fixture", projectId: root, title: "Fixture", directory: root)
        let backend = snapshot(root: root, chat: "fixture")
        let stateOwner = NSObject()
        let admission = WorkspaceSceneActionAdmissionRegistry()
        let panelA = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let panelB = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let selectionA = WorkspaceSceneSelectionPresentation(ownerID: panelA.ownerID, bridge: bridge, initial: backend)
        let selectionB = WorkspaceSceneSelectionPresentation(ownerID: panelB.ownerID, bridge: bridge, initial: backend)
        let mountSwitch = SceneAdmissionMountSwitch()
        let window = mount(AmbiguousSceneAdmissionFixture(
            first: SceneAdmissionFixture(panel: panelA, selection: selectionA, admission: admission, stateOwner: stateOwner),
            second: SceneAdmissionFixture(panel: panelB, selection: selectionB, admission: admission, stateOwner: stateOwner),
            mountSwitch: mountSwitch), offset: 0)
        defer { close(window) }
        try await wait([window]) { panelA.livePresentationID != nil && panelB.livePresentationID != nil }
        #expect(admission.hasWorkspaceAttachment(for: window))
        #expect(!admission.allowsActiveBackend(for: window, stateOwner: stateOwner, backend: backend, bridge: bridge))
        // Unknown teardown cannot make an ambiguous window appear authoritative.
        admission.detach(window: window, attachmentID: UUID())
        #expect(!admission.allowsActiveBackend(for: window, stateOwner: stateOwner, backend: backend, bridge: bridge))
        mountSwitch.showsSecond = false
        try await wait([window]) {
            panelB.livePresentationID == nil
                && admission.allowsActiveBackend(for: window, stateOwner: stateOwner, backend: backend, bridge: bridge)
        }
        admission.detach(window: window, attachmentID: UUID())
        #expect(admission.allowsActiveBackend(for: window, stateOwner: stateOwner, backend: backend, bridge: bridge))
    }

    private func snapshot(root: String, chat: String) -> WorkspaceSceneSelectionSnapshot {
        .init(scope: .init(projectID: root, projectPath: root, chatID: chat, chatDirectory: root),
              projectTitle: "Fixture", chatTitle: "Saved chat")
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = SceneAdmissionFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                                backing: .buffered, defer: false)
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

    private func wait(_ windows: [NSWindow], until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}

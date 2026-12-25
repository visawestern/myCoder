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
@Suite("Exact mounted right-panel disclosure", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspaceRightPanelDisclosureTests {
    @Test("Two mounted scenes retain independent layouts; old selection and native/panel visits cannot toggle")
    func distinctSceneVisits() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let root = "/synthetic/exact-panel-disclosure"
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let chatA = "chat-\u{00E9}"
        let chatB = chatA.decomposedStringWithCanonicalMapping
        try #require(chatA == chatB && !chatA.utf8.elementsEqual(chatB.utf8))
        try db.insertProject(id: root, name: "Fixture", path: root)
        try db.insertSession(id: chatA, projectId: root, title: "A", directory: root)
        try db.insertSession(id: chatB, projectId: root, title: "B", directory: root)
        let selectionA = selection(project: root, path: root, chat: chatA)
        let selectionB = selection(project: root, path: root, chat: chatB)
        let model = BackendModel(bridge: bridge, snapshot: selectionA)
        let first = Pane(), second = Pane()
        let a = mount(SceneProbe(model: model, pane: first)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, initialSelection: selectionA)), offset: 0)
        let b = mount(SceneProbe(model: model, pane: second)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, initialSelection: selectionA)), offset: 440)
        defer { close(a); close(b) }
        try await wait([a, b]) {
            first.matches([.chromecast]) && second.matches([.chromecast])
        }
        let ownerA = try #require(first.owner)
        let ownerB = try #require(second.owner)
        let scene = try #require(first.scene)
        let panel = try #require(first.panel)
        let original = try #require(first.binding)
        #expect(ownerA !== ownerB && ownerA.ownerID == scene.ownerID && scene.ownerID == panel.ownerID)
        original.toggle(.git)
        second.binding?.toggle(.goal)
        try await wait([a, b]) {
            first.matches([.chromecast, .git]) && second.matches([.chromecast, .goal])
        }

        // The shared backend moves to the exact alias, then back. The local
        // visual scene must explicitly follow; a previously retained click
        // cannot mutate a former or returned visit.
        #expect(scene.selectLocal(selectionB, sceneID: scene.ownerID, bridge: bridge, isPrimary: false))
        model.select(selectionB)
        try await wait([a, b]) { first.matches([.chromecast], scope: selectionB.scope) }
        first.binding?.toggle(.terminal)
        try await wait([a]) { first.matches([.chromecast, .terminal], scope: selectionB.scope) }
        #expect(scene.selectLocal(selectionA, sceneID: scene.ownerID, bridge: bridge, isPrimary: false))
        model.select(selectionA)
        original.toggle(.plan)
        try await wait([a, b]) {
            first.matches([.chromecast, .git], scope: selectionA.scope) && first.snapshot?.backendVisit == model.visit
                && second.snapshot?.backendVisit == model.visit
        }
        #expect(second.matches([.chromecast, .goal], scope: selectionA.scope))

        // A backend-only roundtrip cannot revive the old click even when
        // the scene retained its local visit.
        let oldBackendBinding = try #require(first.binding)
        model.select(selectionB)
        model.select(selectionA)
        oldBackendBinding.toggle(.terminal)
        try await wait([a, b]) {
            first.matches([.chromecast, .git], scope: selectionA.scope) && first.snapshot?.backendVisit == model.visit
        }
        let afterBackendLifetime = try #require(first.lifetime)
        let afterBackend = ownerA.binding(scene: scene, panel: panel, sceneID: scene.ownerID,
                                          lifetime: afterBackendLifetime) { model.backend }
        #expect(!afterBackend.isCollapsed(.terminal))

        let oldPanelBinding = try #require(first.binding)
        let oldLifetime = try #require(first.lifetime)
        let oldMount = try #require(oldLifetime.visitID)
        first.visible = false
        try await wait([a, b]) { oldLifetime.visitID == nil }
        oldPanelBinding.toggle(.plan)
        first.visible = true
        try await wait([a, b]) {
            first.matches([.chromecast, .git]) && first.lifetime?.visitID != oldMount
        }
        oldPanelBinding.toggle(.terminal)
        let currentPanelLifetime = try #require(first.lifetime)
        let afterOldPanel = ownerA.binding(scene: scene, panel: panel, sceneID: scene.ownerID,
                                         lifetime: currentPanelLifetime) { model.backend }
        #expect(!afterOldPanel.isCollapsed(.terminal) && !afterOldPanel.isCollapsed(.plan))

        let oldWindowBinding = try #require(first.binding)
        let oldNative = try #require(panel.livePresentationID)
        a.orderOut(nil)
        try await wait([b]) { panel.livePresentationID == nil }
        oldWindowBinding.toggle(.goal)
        a.orderBack(nil)
        try await wait([a, b]) {
            panel.livePresentationID != nil && panel.livePresentationID != oldNative
                && first.matches([.chromecast, .git])
        }
        oldWindowBinding.toggle(.plan)
        let afterOldWindow = ownerA.binding(scene: scene, panel: panel, sceneID: scene.ownerID,
                                          lifetime: currentPanelLifetime) { model.backend }
        #expect(!afterOldWindow.isCollapsed(.plan) && !afterOldWindow.isCollapsed(.goal))
        first.binding?.toggle(.plan)
        try await wait([a, b]) { first.matches([.chromecast, .git, .plan]) }
        a.close()
        try await wait([b]) { panel.livePresentationID == nil && second.matches([.chromecast, .goal]) }
    }

    @Test("A full project/path/chat/directory key cannot share another exact scope's collapse state")
    func exactFullScopeKeys() throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic"))
        let nfc = "/synthetic/root-\u{00E9}", nfd = nfc.decomposedStringWithCanonicalMapping
        try #require(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
        let base = selection(project: "project", path: nfc, chat: "same", directory: "/synthetic/chat")
        let projectAlias = selection(project: "other", path: nfc, chat: "same", directory: "/synthetic/chat")
        let pathAlias = selection(project: "project", path: nfd, chat: "same", directory: "/synthetic/chat")
        let directoryAlias = selection(project: "project", path: nfc, chat: "same", directory: "/synthetic/other")
        let panel = WorkspacePanelVisibilityPresentation(ownerID: UUID(),
            primaryBacking: WorkspacePanelVisibilityPresentation(ownerID: UUID()))
        let scene = WorkspaceSceneSelectionPresentation(ownerID: panel.ownerID, bridge: bridge, initial: base)
        let owner = WorkspaceRightPanelSpoilerPresentation(ownerID: panel.ownerID)
        panel.attachWindow(UUID(), visible: true)
        let lifetime = WorkspaceRightPanelDisclosureLifetime()
        lifetime.appear()
        let model = BackendModel(bridge: bridge, snapshot: base)
        func current() -> RightPanelSpoilerBinding {
            owner.binding(scene: scene, panel: panel, sceneID: panel.ownerID, lifetime: lifetime) { model.backend }
        }
        current().toggle(.git)
        #expect(current().isCollapsed(.git))
        for other in [projectAlias, pathAlias, directoryAlias] {
            model.select(other)
            scene.observeBackend(other, sceneID: panel.ownerID, bridge: bridge, isPrimary: true)
            #expect(!current().isCollapsed(.git))
            model.select(base)
            scene.observeBackend(base, sceneID: panel.ownerID, bridge: bridge, isPrimary: true)
            #expect(current().isCollapsed(.git))
        }
        let foreign = WorkspaceRightPanelSpoilerPresentation(ownerID: UUID())
        let refused = foreign.binding(scene: scene, panel: panel, sceneID: panel.ownerID, lifetime: lifetime) { model.backend }
        refused.toggle(.terminal)
        let foreignAfter = foreign.binding(scene: scene, panel: panel, sceneID: panel.ownerID,
                                           lifetime: lifetime) { model.backend }
        #expect(!foreignAfter.isCollapsed(.terminal))
        #expect(!current().isCollapsed(.terminal))
    }

    @MainActor @Observable
    fileprivate final class BackendModel {
        let bridge: DatabaseBridge
        var snapshot: WorkspaceSceneSelectionSnapshot
        private var revision = UUID()
        init(bridge: DatabaseBridge, snapshot: WorkspaceSceneSelectionSnapshot) {
            self.bridge = bridge
            self.snapshot = snapshot
        }
        var visit: WorkspaceSceneBackendVisit {
            .init(projectOwnershipEpoch: revision, chatOwnershipEpoch: 0)
        }
        var backend: WorkspaceRightPanelSpoilerPresentation.Backend {
            .init(selection: snapshot, visit: visit, bridge: bridge)
        }
        func select(_ snapshot: WorkspaceSceneSelectionSnapshot) {
            self.snapshot = snapshot
            revision = UUID()
        }
    }

    @MainActor @Observable
    fileprivate final class Pane {
        var visible = true
        @ObservationIgnored var owner: WorkspaceRightPanelSpoilerPresentation?
        @ObservationIgnored var scene: WorkspaceSceneSelectionPresentation?
        @ObservationIgnored var panel: WorkspacePanelVisibilityPresentation?
        @ObservationIgnored var lifetime: WorkspaceRightPanelDisclosureLifetime?
        @ObservationIgnored var binding: RightPanelSpoilerBinding?
        @ObservationIgnored var snapshot: Display?
        func matches(_ expected: Set<RightPanelSection>, scope: WorkspaceSceneSelectionScope? = nil) -> Bool {
            guard let snapshot, panel?.livePresentationID != nil, lifetime?.visitID != nil,
                  snapshot.native == panel?.livePresentationID, snapshot.mount == lifetime?.visitID,
                  snapshot.collapsed == expected else { return false }
            return scope.map { $0 == snapshot.scope } ?? true
        }
    }

    fileprivate struct Display: Equatable {
        let scope: WorkspaceSceneSelectionScope
        let backendVisit: WorkspaceSceneBackendVisit
        let localVisit: UUID?
        let native: UUID?
        let mount: UUID?
        let collapsed: Set<RightPanelSection>
    }

    private struct SceneProbe: View {
        let model: BackendModel
        let pane: Pane
        var body: some View {
            VStack {
                if pane.visible { PanelProbe(model: model, pane: pane) }
                else { Text("Hidden right panel") }
            }
        }
    }

    private struct PanelProbe: View {
        @Environment(WorkspaceRightPanelSpoilerPresentation.self) private var owner
        @Environment(WorkspaceSceneSelectionPresentation.self) private var scene
        @Environment(WorkspacePanelVisibilityPresentation.self) private var panel
        @Environment(\.passiveTextPoolOwnerID) private var sceneID
        @State private var lifetime = WorkspaceRightPanelDisclosureLifetime()
        let model: BackendModel
        let pane: Pane

        var body: some View {
            let binding = owner.binding(scene: scene, panel: panel, sceneID: sceneID,
                                        lifetime: lifetime) { model.backend }
            let display = Display(scope: model.snapshot.scope, backendVisit: model.visit,
                localVisit: scene.selection?.visitID, native: panel.livePresentationID, mount: lifetime.visitID,
                collapsed: Set(RightPanelSection.allCases.filter { binding.isCollapsed($0) }))
            VStack {
                ForEach(RightPanelSection.allCases, id: \.self) { section in
                    Button(section.rawValue) { binding.toggle(section) }
                    if !binding.isCollapsed(section) { Text(verbatim: "Open " + section.rawValue) }
                }
            }
            .onAppear { lifetime.appear() }
            .onDisappear { lifetime.disappear() }
            .onChange(of: display, initial: true) { _, next in
                pane.owner = owner
                pane.scene = scene
                pane.panel = panel
                pane.lifetime = lifetime
                pane.binding = binding
                pane.snapshot = next
            }
        }
    }

    private func selection(project: String, path: String, chat: String,
                           directory: String? = nil) -> WorkspaceSceneSelectionSnapshot {
        .init(scope: .init(projectID: project, projectPath: path,
                           chatID: chat, chatDirectory: directory ?? path),
              projectTitle: "Synthetic project", chatTitle: "Synthetic chat")
    }

    private func mount<V: View>(_ root: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 + offset, y: -20_000, width: 400, height: 500)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = NSHostingView(rootView: root)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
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

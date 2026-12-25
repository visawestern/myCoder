import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
import MyCoderUI

/// Two passive mounted scene scopes use actual program-DB read and rename
/// operations on one injected in-memory SQLite database. Explicit refresh,
/// not an invented automatic cross-window event, loads the committed title.
/// No AppState, live profile, provider, or real project participates.
@MainActor
@Suite("Passive workspace shared SQLite scene data", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"))
struct NativePassiveWorkspaceSharedSQLiteTests {
    @Test("Two independent scenes see shared committed chat titles on ordinary local refresh")
    func sharedChatRenameAndRefresh() async throws {
        try #require(TestRunDetector.isRunningTests)
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        _ = try #require(database.startupReadReceipt)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-passive-common-\(UUID())", isDirectory: true)
        let project = ChatSession.normalizedPath(root.appendingPathComponent("first").path)
        let foreign = ChatSession.normalizedPath(root.appendingPathComponent("second").path)
        try database.insertProject(id: project, name: "First", path: project)
        try database.insertProject(id: foreign, name: "Second", path: foreign)
        try database.insertSession(id: "shared", projectId: project, title: "Original", directory: project)
        try database.insertSession(id: "sibling", projectId: project, title: "Sibling", directory: project)
        try database.insertSession(id: "foreign", projectId: foreign, title: "Foreign", directory: foreign)
        let bridgeA = DatabaseBridge(db: database, projectHomeDirectory: root)
        let bridgeB = DatabaseBridge(db: database, projectHomeDirectory: root)
        let workspace = try #require(bridgeA.loadProjects().first { $0.id == project })
        let a = Scene(bridge: bridgeA, workspace: workspace)
        let b = Scene(bridge: bridgeB, workspace: workspace)
        let ra = Receipt(), rb = Receipt()
        _ = NSApplication.shared
        let first = mount(Probe(scene: a, receipt: ra).modifier(WorkspaceSidebarSceneScope()), index: 0)
        let second = mount(Probe(scene: b, receipt: rb).modifier(WorkspaceSidebarSceneScope()), index: 1)
        defer { close(first); close(second) }
        let original = ["shared": "Original", "sibling": "Sibling"]
        let changed = ["shared": "Renamed", "sibling": "Sibling"]
        try await wait([first, second]) {
            ra.matches(original, in: first) && rb.matches(original, in: second)
                && ra.rename != nil && rb.refresh != nil && ra.owner != nil && rb.owner != nil
        }
        let firstOwner = try #require(ra.owner)
        let secondOwner = try #require(rb.owner)
        #expect(firstOwner !== secondOwner)
        #expect(a.visit != b.visit)
        firstOwner.workspaceFilterQuery = "first only"
        secondOwner.workspaceFilterQuery = "second only"

        let rename = try #require(ra.rename)
        rename.trigger()
        try await wait([first, second]) {
            a.didRename && ra.matches(changed, in: first) && rb.matches(original, in: second)
        }
        // The other scene intentionally has not refreshed yet. A separate
        // normal read must be the source of its changed mounted title.
        let refresh = try #require(rb.refresh)
        refresh.trigger()
        try await wait([first, second]) {
            ra.matches(changed, in: first) && rb.matches(changed, in: second)
        }
        #expect(ra.owner === firstOwner && rb.owner === secondOwner)
        #expect(firstOwner.workspaceFilterQuery == "first only")
        #expect(secondOwner.workspaceFilterQuery == "second only")
        #expect(a.lastReadSucceeded && b.lastReadSucceeded)
        let stored = try database.getSessionsByProject(projectId: project, includeArchived: false)
        #expect(Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0.title) }) == changed)
        let foreignRows = try database.getSessionsByProject(projectId: foreign, includeArchived: false)
        #expect(foreignRows.map(\.id) == ["foreign"] && foreignRows.map(\.title) == ["Foreign"])

        close(first)
        let afterClose = try #require(rb.refresh)
        afterClose.trigger()
        try await wait([second]) { ra.didUnmount && rb.matches(changed, in: second) }
        #expect(b.lastReadSucceeded && rb.owner === secondOwner)
        #expect(secondOwner.workspaceFilterQuery == "second only")
        let after = try database.getSessionsByProject(projectId: project, includeArchived: false)
        #expect(Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0.title) }) == changed)
    }

    @MainActor @Observable
    fileprivate final class Scene {
        let bridge: DatabaseBridge
        let workspace: Workspace
        let visit = UUID()
        var rows: [ChatSession] = []
        var didRename = false
        var lastReadSucceeded = false

        init(bridge: DatabaseBridge, workspace: Workspace) {
            self.bridge = bridge
            self.workspace = workspace
        }

        /// - Input: this fixture scene's explicit refresh and immutable ownership.
        /// - Output: actual local chat projection for this scene.
        /// - What: calls the same local reader used by an ordinary AppState.
        /// - Dependencies: WorkspaceChatListRead, injected program DatabaseBridge.
        func refresh() {
            let value = WorkspaceChatListRead.load(
                projectID: workspace.id, selectionGeneration: visit, currentVisit: visit,
                selectedWorkspace: workspace, workspaces: bridge.loadProjects(),
                seedSidebarTree: true, database: bridge)
            if case let .project(owner, roots, _, standalone) = value,
               owner.id == workspace.id, owner.path == workspace.path, standalone.isEmpty {
                rows = roots
                lastReadSucceeded = true
            } else {
                lastReadSucceeded = false
            }
        }

        /// - Input: synthetic scene's explicit chat title button.
        /// - Output: actual committed rename and refreshed projection.
        /// - What: only the injected fixture row is written.
        /// - Dependencies: DatabaseBridge.renameSession and refresh.
        func rename() {
            didRename = bridge.renameSession(id: "shared", title: "Renamed")
            if didRename { refresh() }
        }
    }

    @MainActor
    private final class Receipt {
        var owner: WorkspaceSidebarPresentation?
        var refresh: PrimitiveButtonStyleConfiguration?
        var rename: PrimitiveButtonStyleConfiguration?
        var fields: [String: NSTextField] = [:]
        var didUnmount = false

        func matches(_ expected: [String: String], in window: NSWindow) -> Bool {
            guard !didUnmount, Set(fields.keys) == Set(expected.keys) else { return false }
            return expected.allSatisfy { id, title in
                guard let field = fields[id] else { return false }
                return field.window === window && field.stringValue == title && !field.isHiddenOrHasHiddenAncestor
            }
        }
    }

    private struct CaptureAction: PrimitiveButtonStyle {
        let receipt: Receipt
        let isRename: Bool
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear {
                if isRename { receipt.rename = configuration } else { receipt.refresh = configuration }
            }
        }
    }

    private struct NativeRow: NSViewRepresentable {
        let id: String
        let title: String
        let receipt: Receipt
        func makeNSView(context: Context) -> NSTextField {
            let field = NSTextField(labelWithString: title)
            receipt.fields[id] = field
            return field
        }
        func updateNSView(_ field: NSTextField, context: Context) {
            field.stringValue = title
            receipt.fields[id] = field
        }
    }

    private struct Probe: View {
        @Environment(WorkspaceSidebarPresentation.self) private var owner
        let scene: Scene
        let receipt: Receipt

        var body: some View {
            VStack {
                Button("Refresh", action: scene.refresh)
                    .buttonStyle(CaptureAction(receipt: receipt, isRename: false))
                Button("Rename fixture chat", action: scene.rename)
                    .buttonStyle(CaptureAction(receipt: receipt, isRename: true))
                ForEach(scene.rows, id: \.id) { row in
                    NativeRow(id: row.id, title: row.title, receipt: receipt)
                        .frame(width: 220, height: 20)
                }
            }
            .onAppear {
                receipt.owner = owner
                receipt.didUnmount = false
                scene.refresh()
            }
            .onDisappear { receipt.didUnmount = true }
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func mount<V: View>(_ content: V, index: Int) -> NSWindow {
        let frame = NSRect(x: -20_000 - CGFloat(index * 440), y: -20_000, width: 400, height: 280)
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

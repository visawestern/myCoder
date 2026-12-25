import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
import MyCoderUI

/// The fixture owns its passive selection and captures the ordinary local
/// projection reader's actual visit result. It never creates an AppState,
/// active chat, command, provider, system preference or real workspace.
@MainActor @Observable
fileprivate final class DistinctProjectionFixture {
    let bridge: DatabaseBridge
    let projects: [Workspace]
    private(set) var selected: Workspace
    private(set) var visit = UUID()
    private(set) var rows: [ChatSession] = []

    init(bridge: DatabaseBridge, projects: [Workspace], selected: Workspace) {
        self.bridge = bridge
        self.projects = projects
        self.selected = selected
    }

    /// - Input: one explicit fixture project choice.
    /// - Output: a new passive visit and its actual local projection.
    /// - What: no active navigation or persistence of selection.
    /// - Dependencies: WorkspaceChatListRead.
    func select(_ project: Workspace) {
        selected = project
        visit = UUID()
        _ = refresh(projectID: project.id, generation: visit)
    }

    /// - Input: immutable request project and visit receipt.
    /// - Output: whether the ordinary reader returned this exact projection.
    /// - What: stale requests cannot overwrite visible fixture rows.
    /// - Dependencies: WorkspaceChatListRead.load, injected DatabaseBridge.
    @discardableResult
    func refresh(projectID: String, generation: UUID) -> Bool {
        let result = WorkspaceChatListRead.load(
            projectID: projectID, selectionGeneration: generation,
            currentVisit: visit, selectedWorkspace: selected,
            workspaces: projects, seedSidebarTree: true, database: bridge)
        guard case let .project(workspace, roots, _, standalone) = result,
              workspace.id == selected.id, workspace.path == selected.path,
              standalone.isEmpty else { return false }
        rows = roots
        return true
    }
}

@MainActor
fileprivate final class DistinctProjectionReceipt {
    var scope: WorkspaceSidebarPresentation?
    var choices: [String: PrimitiveButtonStyleConfiguration] = [:]
    var fields: [String: NSTextField] = [:]

    func matches(_ expected: [String: String], in window: NSWindow) -> Bool {
        let live = fields.filter { id, field in
            field.window === window && field.identifier?.rawValue == id
                && !field.isHiddenOrHasHiddenAncestor
        }
        return Set(live.keys) == Set(expected.keys) && expected.allSatisfy { id, title in
            live[id]?.stringValue == title
        }
    }
}

fileprivate struct DistinctProjectionCapture: PrimitiveButtonStyle {
    let receipt: DistinctProjectionReceipt
    let projectID: String

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { receipt.choices[projectID] = configuration }
    }
}

fileprivate struct DistinctProjectionNativeTitle: NSViewRepresentable {
    let row: ChatSession
    let receipt: DistinctProjectionReceipt

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(labelWithString: row.title)
        updateNSView(field, context: context)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.identifier = NSUserInterfaceItemIdentifier(row.id)
        field.stringValue = row.title
        receipt.fields[row.id] = field
    }
}

fileprivate struct DistinctProjectionSurface: View {
    @Environment(WorkspaceSidebarPresentation.self) private var presentation
    let fixture: DistinctProjectionFixture
    let receipt: DistinctProjectionReceipt

    var body: some View {
        VStack {
            ForEach(fixture.projects, id: \.id) { project in
                Button(project.name) { fixture.select(project) }
                    .buttonStyle(DistinctProjectionCapture(receipt: receipt, projectID: project.id))
            }
            ForEach(fixture.rows, id: \.id) { row in
                DistinctProjectionNativeTitle(row: row, receipt: receipt)
                    .frame(width: 200, height: 20)
            }
        }
        .onAppear {
            receipt.scope = presentation
            fixture.refresh(projectID: fixture.selected.id, generation: fixture.visit)
        }
    }
}

fileprivate final class DistinctProjectionWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Passive workspace distinct local projections", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveWorkspaceDistinctProjectionTests {
    @Test("Two mounted passive scenes reject stale A-B-A reads and keep exact separate stored project rows")
    func distinctProjectsAndVisits() async throws {
        try #require(TestRunDetector.isRunningTests)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        _ = try #require(db.startupReadReceipt)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-passive-distinct-\(UUID())", isDirectory: true)
        let alphaID = ChatSession.normalizedPath(root.appendingPathComponent("alpha").path)
        let betaID = ChatSession.normalizedPath(root.appendingPathComponent("beta").path)
        try db.insertProject(id: alphaID, name: "Alpha", path: alphaID)
        try db.insertProject(id: betaID, name: "Beta", path: betaID)
        try db.insertSession(id: "alpha-1", projectId: alphaID, title: "A one", directory: alphaID)
        try db.insertSession(id: "alpha-2", projectId: alphaID, title: "A two", directory: alphaID)
        try db.insertSession(id: "beta-1", projectId: betaID, title: "B one", directory: betaID)
        let bridgeA = DatabaseBridge(db: db, projectHomeDirectory: root)
        let bridgeB = DatabaseBridge(db: db, projectHomeDirectory: root)
        let projects = bridgeA.loadProjects()
        let alpha = try #require(projects.first { $0.id == alphaID })
        let beta = try #require(projects.first { $0.id == betaID })
        let a = DistinctProjectionFixture(bridge: bridgeA, projects: projects, selected: alpha)
        let b = DistinctProjectionFixture(bridge: bridgeB, projects: projects, selected: beta)
        let ra = DistinctProjectionReceipt(), rb = DistinctProjectionReceipt()
        _ = NSApplication.shared
        let first = mount(DistinctProjectionSurface(fixture: a, receipt: ra)
            .modifier(WorkspaceSidebarSceneScope()), offset: 0)
        let second = mount(DistinctProjectionSurface(fixture: b, receipt: rb)
            .modifier(WorkspaceSidebarSceneScope()), offset: 440)
        defer { close(first); close(second) }
        let alphaRows = ["alpha-1": "A one", "alpha-2": "A two"]
        let betaRows = ["beta-1": "B one"]
        try await wait([first, second]) {
            ra.matches(alphaRows, in: first) && rb.matches(betaRows, in: second)
                && ra.choices[alphaID] != nil && ra.choices[betaID] != nil
        }
        let scopeA = try #require(ra.scope)
        let scopeB = try #require(rb.scope)
        #expect(scopeA !== scopeB)
        let originalA = a.visit, originalB = b.visit
        scopeA.workspaceFilterQuery = "A only"
        scopeB.workspaceFilterQuery = "B only"

        let toBeta = try #require(ra.choices[betaID])
        toBeta.trigger()
        try await wait([first, second]) {
            a.selected.id == betaID && a.visit != originalA
                && ra.matches(betaRows, in: first) && rb.matches(betaRows, in: second)
        }
        let intermediateA = a.visit
        let staleBeforeReturn = a.refresh(projectID: alphaID, generation: originalA)
        #expect(!staleBeforeReturn)
        #expect(a.rows.map(\.id) == ["beta-1"])

        let toAlpha = try #require(ra.choices[alphaID])
        toAlpha.trigger()
        try await wait([first, second]) {
            a.selected.id == alphaID && a.visit != intermediateA && a.visit != originalA
                && ra.matches(alphaRows, in: first) && rb.matches(betaRows, in: second)
        }
        // Both old visits and the peer's valid token are invalid in this owner,
        // including the same project ID in the original A visit.
        let oldA = a.refresh(projectID: alphaID, generation: originalA)
        let oldBeta = a.refresh(projectID: betaID, generation: intermediateA)
        let peer = a.refresh(projectID: betaID, generation: originalB)
        #expect(!oldA && !oldBeta && !peer)
        #expect(b.visit == originalB && b.selected.id == betaID)
        #expect(scopeA.workspaceFilterQuery == "A only" && scopeB.workspaceFilterQuery == "B only")
        try await wait([first, second]) {
            ra.matches(alphaRows, in: first) && rb.matches(betaRows, in: second)
        }
        close(first)
        let refreshed = b.refresh(projectID: betaID, generation: originalB)
        #expect(refreshed)
        try await wait([second]) { rb.matches(betaRows, in: second) }
        #expect(rb.scope === scopeB && scopeB.workspaceFilterQuery == "B only")
        let savedA = try db.getSessionsByProject(projectId: alphaID)
        let savedB = try db.getSessionsByProject(projectId: betaID)
        #expect(Dictionary(uniqueKeysWithValues: savedA.map { ($0.id, $0.title) }) == alphaRows)
        #expect(Dictionary(uniqueKeysWithValues: savedB.map { ($0.id, $0.title) }) == betaRows)
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = DistinctProjectionWindow(contentRect: frame, styleMask: [.borderless],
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

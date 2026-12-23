import AppKit
import Foundation
import SwiftUI
import Testing
import SQLite3
import MyCoderCore
import MyCoderUI

/// This suite mounts only the production passive scene modifier. The rows
/// are injected from a unique physical SQLite fixture, not the application
/// database. No AppState, model/provider, preference domain, app theme,
/// registry, or profile files participate. The existing full-window QA gate
/// is not relaxed; this fixture neither selects a live chat nor tests routing.
@MainActor
@Suite("Passive workspace sidebar scenes", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"))
struct NativePassiveWorkspaceSidebarSceneTests {
    @Test("Two mounted scene scopes filter and hide independently; closing one keeps the other and the fixture rows")
    func independentMountedScopes() async throws {
        let fixture = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("mycoder-passive-sidebar-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: fixture) }
            catch { Issue.record("Could not remove the owned sidebar fixture: \(error)") }
        }
        let database = try FixtureDatabase(at: fixture.appendingPathComponent("sidebar.sqlite"))
        try database.seed()
        let rows = try database.readProjects()
        try #require(rows.map(\.id) == ["alpha", "beta"])

        let first = MountedReceipt()
        let second = MountedReceipt()
        _ = NSApplication.shared
        let firstWindow = mount(
            SidebarProbe(projects: rows, receipt: first).modifier(WorkspaceSidebarSceneScope()), index: 0)
        let secondWindow = mount(
            SidebarProbe(projects: rows, receipt: second).modifier(WorkspaceSidebarSceneScope()), index: 1)
        defer {
            unmount(firstWindow)
            unmount(secondWindow)
        }

        let both = SceneSnapshot(isVisible: true, ids: ["alpha", "beta"])
        try await wait(windows: [firstWindow, secondWindow]) {
            first.snapshot == both && second.snapshot == both
        }
        let firstVisibility = try #require(first.visibility)
        let firstPresentation = try #require(first.presentation)
        let secondVisibility = try #require(second.visibility)
        let secondPresentation = try #require(second.presentation)
        #expect(firstVisibility !== secondVisibility)
        #expect(firstPresentation !== secondPresentation)

        firstPresentation.workspaceFilterQuery = "Alpha"
        try await wait(windows: [firstWindow, secondWindow]) {
            first.snapshot == SceneSnapshot(isVisible: true, ids: ["alpha"])
                && second.snapshot == both
        }
        #expect(secondPresentation.workspaceFilterQuery.isEmpty)

        firstVisibility.isVisible = false
        secondPresentation.workspaceFilterQuery = "Beta"
        try await wait(windows: [firstWindow, secondWindow]) {
            first.snapshot == SceneSnapshot(isVisible: false, ids: [])
                && second.snapshot == SceneSnapshot(isVisible: true, ids: ["beta"])
        }
        #expect(secondVisibility.isVisible)

        unmount(firstWindow)
        secondPresentation.workspaceFilterQuery = ""
        try await wait(windows: [secondWindow]) {
            first.didUnmount && second.snapshot == both
        }
        #expect(second.presentation === secondPresentation)
        #expect(second.visibility === secondVisibility)
        #expect(try database.readProjects() == rows)
    }

    /// Direct SDK SQLite connection, with no DatabaseManager or error logging
    /// fallback. Its schema is deliberately just the injected display fixture.
    private final class FixtureDatabase {
        private let db: OpaquePointer

        private enum Failure: Error {
            case sqlite(Int32)
            case incompleteRow
        }

        init(at url: URL) throws {
            var connection: OpaquePointer?
            let code = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
            guard code == SQLITE_OK, let connection else {
                if let connection { sqlite3_close_v2(connection) }
                throw Failure.sqlite(code)
            }
            db = connection
        }

        deinit { sqlite3_close_v2(db) }

        /// - Input: the fixture connection only.
        /// - Output: two known synthetic project rows on this physical database.
        /// - What: writes only fixed fixture data, with no app persistence path.
        /// - Dependencies: sqlite3_exec.
        func seed() throws {
            try execute("CREATE TABLE fixture_projects (id TEXT PRIMARY KEY, name TEXT NOT NULL, path TEXT NOT NULL)")
            try execute("INSERT INTO fixture_projects VALUES ('alpha', 'Alpha', '/synthetic/alpha')")
            try execute("INSERT INTO fixture_projects VALUES ('beta', 'Beta', '/synthetic/beta')")
        }

        private func execute(_ sql: String) throws {
            let code = sqlite3_exec(db, sql, nil, nil, nil)
            guard code == SQLITE_OK else { throw Failure.sqlite(code) }
        }

        /// - Input: this fixture's private handle.
        /// - Output: typed injected project rows; SQL failures throw.
        /// - What: reads only the fixture table, never resolves a shared database.
        /// - Dependencies: SQLite prepared statements.
        func readProjects() throws -> [Workspace] {
            var prepared: OpaquePointer?
            let sql = "SELECT id, name, path FROM fixture_projects ORDER BY id"
            let code = sqlite3_prepare_v2(db, sql, -1, &prepared, nil)
            guard code == SQLITE_OK, let statement = prepared else {
                if let prepared { sqlite3_finalize(prepared) }
                throw Failure.sqlite(code)
            }
            defer { sqlite3_finalize(statement) }
            var projects: [Workspace] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { return projects }
                guard result == SQLITE_ROW else { throw Failure.sqlite(result) }
                guard let id = sqlite3_column_text(statement, 0),
                      let name = sqlite3_column_text(statement, 1),
                      let path = sqlite3_column_text(statement, 2) else { throw Failure.incompleteRow }
                projects.append(Workspace(id: String(cString: id), name: String(cString: name),
                                          path: String(cString: path)))
            }
        }
    }

    /// - Input: a passive view and fixture window index.
    /// - Output: a borderless offscreen window; it never becomes key.
    /// - What: attaches the actual SwiftUI environment scope for lifecycle observations.
    /// - Dependencies: NSHostingView, NSWindow.
    private func mount<V: View>(_ view: V, index: Int) -> NSWindow {
        let frame = NSRect(x: -19000 - CGFloat(index) * 500, y: -19000, width: 400, height: 260)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func unmount(_ window: NSWindow) {
        guard window.contentView != nil else { return }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    /// - Input: only fixture windows and the required observed render receipt.
    /// - Output: success on observed state, otherwise a bounded failure.
    /// - What: pumps layout without keyboard, mouse, or external app actions.
    /// - Dependencies: ContinuousClock, AppKit layout.
    private func wait(windows: [NSWindow], until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed() && ContinuousClock.now < deadline {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(observed(), "The expected mounted-view receipt did not arrive")
    }

    private struct SceneSnapshot: Equatable {
        let isVisible: Bool
        let ids: [String]
    }

    @MainActor
    private final class MountedReceipt {
        var visibility: WorkspaceSidebarVisibility?
        var presentation: WorkspaceSidebarPresentation?
        var snapshot: SceneSnapshot?
        var didUnmount = false
    }

    /// A small fixture consumer of the exact production environment modifier.
    /// The projection is the real WorkspaceSidebarPresentation implementation.
    @MainActor
    private struct SidebarProbe: View {
        @Environment(WorkspaceSidebarVisibility.self) private var visibility
        @Environment(WorkspaceSidebarPresentation.self) private var presentation
        let projects: [Workspace]
        let receipt: MountedReceipt

        private var snapshot: SceneSnapshot {
            SceneSnapshot(isVisible: visibility.isVisible,
                          ids: visibility.isVisible
                              ? presentation.projects(from: projects, knownSessions: []).map(\.id).sorted()
                              : [])
        }

        var body: some View {
            let value = snapshot
            VStack(alignment: .leading) {
                if value.isVisible {
                    ForEach(value.ids, id: \.self) { id in
                        Text(verbatim: id)
                    }
                } else {
                    Text(verbatim: "Fixture sidebar hidden")
                }
            }
            .onAppear {
                receipt.visibility = visibility
                receipt.presentation = presentation
                receipt.snapshot = value
            }
            .onChange(of: value) { _, next in
                receipt.snapshot = next
            }
            .onDisappear { receipt.didUnmount = true }
        }
    }
}

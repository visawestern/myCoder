import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("AppState: chat record ownership (3.2)")
struct AppStateSessionRecordsTests {
    @Test("A stale sidebar row cannot overwrite the selected record")
    func selectingStaleRowKeepsCurrentRecord() {
        let state = AppState(defaults: TestDefaults("session-records-select"))
        let stale = ChatSession(id: "a", title: "Original title")
        state.sessions = [stale]
        state.selectedSession = stale
        state.sessions[0].title = "Current title"
        state.sessions[0].sessionGoal = "Current goal"
        state.sessions[0].contextModeRaw = ContextMode.pointContext.rawValue

        #expect(state.selectedSession?.title == "Current title")
        #expect(state.currentSessionGoal == "Current goal")
        #expect(state.contextMode == .pointContext)

        state.selectedSession = stale
        #expect(state.selectedSession?.title == "Current title")
        #expect(state.currentSessionGoal == "Current goal")
        #expect(state.contextMode == .pointContext)

        state.selectedSession = nil
        #expect(state.selectedSession == nil)
        #expect(state.sessions.first?.title == "Current title")
    }

    @Test("Refreshing a list replaces the active record without losing selection")
    func listRefreshUsesLoadedRecord() {
        let state = AppState(defaults: TestDefaults("session-records-refresh"))
        let original = ChatSession(id: "a", title: "Selected outside list", sessionGoal: "Old")
        state.selectedSession = original
        #expect(state.sessions.isEmpty)
        #expect(state.selectedSession?.id == original.id)

        let replacement = ChatSession(id: original.id, title: "Loaded", sessionGoal: "New")
        state.sessions = [replacement, ChatSession(id: "b")]
        #expect(state.selectedSession?.title == "Loaded")
        #expect(state.currentSessionGoal == "New")

        state.sessions.reverse()
        #expect(state.selectedSession?.id == original.id)
        #expect(state.currentSessionGoal == "New")

        state.sessions.removeLast()
        state.selectedSession = original
        #expect(state.selectedSession?.id == original.id)
        #expect(state.currentSessionGoal == "New")
        #expect(state.sessions.map(\.id) == ["b"])
    }

    @Test("Selected project sidebar prefers the existing loaded chat without replacing its membership")
    func sidebarUsesLoadedRecordOnlyForSelectedProject() throws {
        let state = AppState(defaults: TestDefaults("session-records-sidebar"))
        let selected = Workspace(id: "selected", name: "Selected", path: "/fixtures/selected")
        let other = Workspace(id: "other", name: "Other", path: "/fixtures/other")
        state.workspaces = [selected, other]
        state.selectedWorkspace = selected
        let stale = ChatSession(id: "a", title: "Old title", directory: selected.path)
        let current = ChatSession(id: "a", title: "Current title", directory: selected.path, sessionGoal: "New goal")
        let cachedOnly = ChatSession(id: "b", title: "Cached only", directory: selected.path)
        let foreign = ChatSession(id: "c", title: "Other cached", directory: other.path)
        let foreignLoaded = ChatSession(id: "c", title: "Other loaded", directory: other.path)
        let staleMoved = ChatSession(id: "d", title: "Selected snapshot", directory: selected.path)
        let moved = ChatSession(id: "d", title: "Other project", directory: other.path)
        state.sessions = [current, foreignLoaded, moved]
        state.sidebarProjectSessions = [selected.id: [stale, cachedOnly, staleMoved], other.id: [foreign]]

        let visible = state.sidebarSessions(for: selected)
        #expect(visible.map(\.id) == [stale.id, cachedOnly.id, staleMoved.id])
        #expect(visible.first?.title == current.title)
        #expect(visible.first?.sessionGoal == current.sessionGoal)
        #expect(visible.last?.title == staleMoved.title)
        #expect(state.sidebarSessions(for: other).first?.title == foreign.title)
        #expect(state.sidebarProjectSessions[selected.id]?.first?.title == stale.title)
        #expect(state.sidebarKnownSessions.first { $0.id == stale.id }?.title == current.title)

        let node = try #require(state.sidebarTreeItems.compactMap { item -> SidebarProjectNode? in
            if case .project(let node) = item, node.id == selected.id { return node }
            return nil
        }.first)
        #expect(node.sessions.first { $0.id == stale.id }?.title == current.title)
    }

    @Test("Legacy layout and context keys still restore after a new AppState is created")
    func legacyDefaultsRestoreAfterRelaunch() {
        let defaults = TestDefaults("session-records-legacy")
        defaults.set(false, forKey: "com.mycoder.pointContextEnabled")
        defaults.set(true, forKey: "com.mycoder.showGoal")
        defaults.set(ConsolePlacement.bottomPanel.rawValue, forKey: "com.mycoder.consolePlacement")

        let state = AppState(defaults: defaults)
        #expect(state.contextMode == .normal)
        #expect(state.showGoal)
        #expect(state.consolePlacement == .bottomPanel)

        state.consoleVisible = true
        #expect(!state.showGoal)
        #expect(state.sidebarVisible)
        let reopened = AppState(defaults: defaults)
        #expect(!reopened.showGoal && !reopened.consoleVisible)
        #expect(reopened.consolePlacement == .bottomPanel)
        #expect(reopened.contextMode == .normal)
    }
}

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

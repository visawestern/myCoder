import Foundation
import Testing
@testable import myCoder

/// Behavioral coverage for small AppState glue helpers that were never
/// exercised. Isolated UserDefaults domain; no network, no real database.
@MainActor
@Suite("AppState glue — недостающие хелперы")
struct AppStateGlueCoverageTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "glue-\(UUID().uuidString)")!)
    }

    @Test("toggleSidebarPin: вставляет, удаляет и сохраняет")
    func toggleSidebarPin() {
        let state = makeState()
        let id = "item-\(UUID().uuidString)"
        #expect(!state.pinnedSidebarItemIDs.contains(id))
        state.toggleSidebarPin(id: id)
        #expect(state.pinnedSidebarItemIDs.contains(id))
        state.toggleSidebarPin(id: id)
        #expect(!state.pinnedSidebarItemIDs.contains(id))
    }

    @Test("sessions(for:): фильтрация по workspace и сортировка по updatedAt")
    func sessionsForWorkspace() {
        let state = makeState()
        let ws = Workspace(id: "ws-\(UUID().uuidString)", name: "P", path: "/tmp/p")
        let now = Date()
        let s1 = ChatSession(id: "s1", title: "a", updatedAt: now, directory: "/tmp/p")
        let s2 = ChatSession(id: "s2", title: "b", updatedAt: now.addingTimeInterval(10), directory: "/tmp/p")
        let other = ChatSession(id: "s3", title: "c", updatedAt: now, directory: "/tmp/other")
        state.sessions = [s1, s2, other]

        let result = state.sessions(for: ws)
        #expect(result.map(\.id) == ["s2", "s1"])
        #expect(!result.contains { $0.id == "s3" })
    }

    @Test("openSettings: включает флаг настроек")
    func openSettings() {
        let state = makeState()
        #expect(!state.showSettings)
        state.openSettings()
        #expect(state.showSettings)
    }
}

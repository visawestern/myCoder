import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

@MainActor
@Suite("Project tab strip — REST and state")
struct ProjectTabStripIntegrationTests {

    private func state() -> AppState {
        let appState = AppState(defaults: UserDefaults(suiteName: "tabs-\(UUID().uuidString)")!)
        appState.workspaces = [
            Workspace(id: "a", name: "Alpha", path: "/tmp/a"),
            Workspace(id: "b", name: "Beta", path: "/tmp/b")
        ]
        return appState
    }

    @Test func catalogContainsTabActions() {
        let names = AppActionRouter.catalog.compactMap { $0["name"] as? String }
        for name in ["tabs.open", "tabs.select", "tabs.close", "tabs.newChat", "tabs.state", "ui.titlebar"] {
            #expect(names.contains(name), "missing \(name)")
        }
    }

    @Test func titlebarStateReportsChatTabs() async throws {
        let snapshot = try await AppActionRouter.shared.perform(
            action: "ui.titlebar", params: [:], appState: state())
        // Вкладки чатов живут в toolbar строки заголовка (TitlebarTabsToolbar).
        #expect(snapshot["titleHidden"] as? Bool != nil)
        #expect(snapshot["hasToolbar"] as? Bool != nil)
        #expect(snapshot["chatTabs"] as? [[String: Any]] != nil)
        #expect(snapshot["windowTitle"] as? String != nil)
        // Диагностика карусели: видно первые 10, остальные — в прокрутке.
        #expect(snapshot["stripTabsPerRowLimit"] as? Int == TitlebarTabsLogic.tabsPerRowLimit)
        #expect(snapshot["stripVisibleCount"] as? Int != nil)
        #expect(snapshot["stripViewportWidth"] as? Double != nil)
        #expect(snapshot["stripContentWidth"] as? Double != nil)
    }

    @Test func openSelectCloseAndSnapshot() async throws {
        let appState = state()
        let router = AppActionRouter.shared
        _ = try await router.perform(action: "tabs.open", params: ["id": "a"], appState: appState)
        _ = try await router.perform(action: "tabs.open", params: ["id": "b"], appState: appState)
        #expect(appState.openProjectTabIDs == ["a", "b"])
        #expect(appState.recentProjectTabIDs == ["b", "a"])

        let snapshot = try await router.perform(action: "tabs.state", params: [:], appState: appState)
        #expect((snapshot["tabs"] as? [String]) == ["a", "b"])
        #expect(snapshot["canChangeBeforeFirstMessage"] as? Bool == true)

        let closed = try await router.perform(action: "tabs.close", params: ["id": "b"], appState: appState)
        #expect(closed["ok"] as? Bool == true)
        #expect(appState.openProjectTabIDs == ["a"])
        #expect(closed["next"] as? String == "a")

        // Standalone — отдельная вкладка, не project workspace.
        _ = try await router.perform(
            action: "tabs.open",
            params: ["id": ChatSession.standaloneProjectKey], appState: appState)
        #expect(appState.openProjectTabIDs.contains(ChatSession.standaloneProjectKey))
    }
}

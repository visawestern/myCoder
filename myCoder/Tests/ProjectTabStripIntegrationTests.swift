import Foundation
import Testing
@testable import myCoder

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
        // Вкладки чатов живут в toolbar строки заголовка
        // (TitlebarTabsToolbar).
        #expect(snapshot["titleHidden"] as? Bool != nil)
        #expect(snapshot["hasToolbar"] as? Bool != nil)
        #expect(snapshot["chatTabs"] as? [[String: Any]] != nil)
        #expect(snapshot["windowTitle"] as? String != nil)
        // Раскладка полосы: без неё живую полосу вкладок не проверить —
        // при 15 вкладках вкладки исчезали из тулбара, а диагностика молчала.
        #expect(snapshot["stripTabCount"] as? Int != nil)
        #expect(snapshot["stripRows"] as? [Int] != nil)
        #expect(snapshot["stripVisibleCount"] as? Int != nil)
        #expect(snapshot["stripTabWidth"] as? CGFloat != nil)
        #expect(snapshot["stripWindowWidth"] as? CGFloat != nil)
        #expect(snapshot["stripViewportWidth"] as? CGFloat != nil)
    }

    @Test func titlebarStripLayoutIsConsistentWithItsAvailableWidth() async throws {
        let appState = state()
        appState.openChatTabs = (0..<15).map { ChatTab(id: "c\($0)", title: "чат \($0)", directory: "/tmp") }
        let snapshot = try await AppActionRouter.shared.perform(
            action: "ui.titlebar", params: [:], appState: appState)
        #expect(snapshot["stripTabCount"] as? Int == 15)
        // Диагностика не придумывает чисел: ряды и видимое число — ровно те,
        // что даёт раскладка от замеренной ширины. В юнит-тестах окна нет,
        // поэтому проверяем инвариант, а не конкретную ширину.
        guard let available = snapshot["stripAvailable"] as? CGFloat,
              let viewport = snapshot["stripViewportWidth"] as? CGFloat,
              let rows = snapshot["stripRows"] as? [Int],
              let visible = snapshot["stripVisibleCount"] as? Int else {
            Issue.record("раскладка полосы не отдана диагностикой")
            return
        }
        let expected = TitlebarTabsLogic.layout(available: viewport, count: 15)
        #expect(rows == expected.rows)
        #expect(visible == min(expected.rows.first ?? 0, 15))
        // Видно не больше 10 вкладок — остальные прокручиваются.
        #expect(visible <= TitlebarTabsLogic.tabsPerRowLimit)
        #expect(visible >= 1)
        // Все 15 вкладок распределены по рядам без потери.
        #expect(rows.reduce(0, +) == 15)
        #expect(viewport <= available)
    }

    @Test func titlebarStripRowsFollowRealWindowWidth() async throws {
        // Диагностика берёт ширину окна из AppKit: ширина полосы считается
        // от неё, и в ряд влезает до `tabsPerRowLimit` вкладок — остальные
        // уезжают в горизонтальную прокрутку (owner directive 2026-12-04).
        let wideAvailable = TitlebarTabsLogic.stripWidth(windowWidth: 1400)
        let wideViewport = TitlebarTabsLogic.tabsViewportWidth(available: wideAvailable)
        let wide = TitlebarTabsLogic.layout(available: wideViewport, count: 15)
        #expect(wide.rows == [10, 5])
        // Видно максимум 10 вкладок, остальные 5 — за пределами видимой части.
        #expect((wide.rows.first ?? 0) == TitlebarTabsLogic.tabsPerRowLimit)
        #expect(wide.rows.reduce(0, +) == 15)
        // Закреплённая «+» всегда вне прокручиваемой части.
        #expect(wideViewport <= wideAvailable - TitlebarTabsLogic.controlsReserve
                + TitlebarTabsLogic.controlsReserve)
        #expect(wideViewport == wideAvailable - TitlebarTabsLogic.controlsReserve)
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

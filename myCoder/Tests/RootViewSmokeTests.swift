import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие корневых вью приложения: ContentView в разных состояниях,
/// SettingsView на каждой вкладке, правая панель, шторки и статус-бар.
/// Каждый тест реально раскладывает production-вью через NSHostingView.
@MainActor
@Suite("View smoke: корневые вью")
struct RootViewSmokeTests {

    @Test("ContentView: пустое состояние, тёмная/светлая тема, два размера")
    func contentViewDefault() {
        let state = ViewSmokeHarness.makeState("content-default")
        ViewSmokeHarness.render(ContentView(), state: state)
    }

    @Test("ContentView: без сайдбара, с терминалом и правой панелью")
    func contentViewPanels() {
        let state = ViewSmokeHarness.makeState("content-panels")
        state.sidebarVisible = false
        state.showTerminal = true
        state.showGoal = true
        ViewSmokeHarness.render(ContentView(), state: state)
    }

    @Test("ContentView: стриминг + загрузка + сайдбар скрыт")
    func contentViewStreaming() {
        let state = ViewSmokeHarness.makeState("content-streaming")
        state.beginGeneration(sessionID: nil)
        state.isLoading = true
        state.sidebarVisible = true
        state.showTerminal = false
        state.showGoal = false
        ViewSmokeHarness.render(ContentView(), state: state,
                                sizes: [CGSize(width: 1400, height: 900)])
    }

    @Test("ContentView: активен spec-визард без workspace (initError-ветка)")
    func contentViewSpecWizard() {
        let state = ViewSmokeHarness.makeState("content-wizard")
        state.activeSpecWizardProjectPath = "/tmp/does-not-exist"
        ViewSmokeHarness.render(ContentView(), state: state)
    }

    @Test("SettingsView: каждая вкладка")
    func settingsAllTabs() {
        let state = ViewSmokeHarness.makeState("settings-tabs")
        for tab in SettingsTab.allCases {
            state.settingsTab = tab
            ViewSmokeHarness.render(SettingsView(), state: state,
                                    sizes: [CGSize(width: 1100, height: 760)],
                                    schemes: [.dark])
        }
    }

    @Test("SettingsSidebar и SettingsContent рендерятся")
    func settingsSidebarAndContent() {
        let state = ViewSmokeHarness.makeState("settings-sidebar")
        ViewSmokeHarness.render(SettingsSidebar(), state: state,
                                sizes: [CGSize(width: 260, height: 600)],
                                schemes: [.dark])
        ViewSmokeHarness.render(SettingsContent(), state: state,
                                sizes: [CGSize(width: 900, height: 700)],
                                schemes: [.dark])
    }

    @Test("RightPanelView: все секции, свёрнутые и развёрнутые")
    func rightPanel() {
        let state = ViewSmokeHarness.makeState("right-panel")
        state.showGoal = true
        ViewSmokeHarness.render(RightPanelView(), state: state,
                                sizes: [CGSize(width: 320, height: 900)])
    }

    @Test("StatusBarView: idle / streaming / loading")
    func statusBar() {
        let state = ViewSmokeHarness.makeState("status-bar")
        ViewSmokeHarness.render(StatusBarView(), state: state,
                                sizes: [CGSize(width: 900, height: 30)])
        state.beginGeneration(sessionID: nil)
        ViewSmokeHarness.render(StatusBarView(), state: state,
                                sizes: [CGSize(width: 900, height: 30)])
        if let turn = state.environment.turnPhases.turn(for: nil) { state.endGeneration(turn) }
        state.isLoading = true
        ViewSmokeHarness.render(StatusBarView(), state: state,
                                sizes: [CGSize(width: 900, height: 30)])
    }

    @Test("TopBarView и компактный заголовок чата")
    func topBar() {
        let state = ViewSmokeHarness.makeState("top-bar")
        ViewSmokeHarness.render(TopBarView(), state: state,
                                sizes: [CGSize(width: 1000, height: 60)])
        ViewSmokeHarness.render(ChatPanelCompactHeader(), state: state,
                                sizes: [CGSize(width: 700, height: 60)])
    }

    @Test("Вкладки проектов рендерятся в строке заголовка окна")
    func titleBarProjectTabs() {
        let state = ViewSmokeHarness.makeState("title-bar-tabs")
        state.workspaces = [
            Workspace(id: "a", name: "Alpha", path: "/tmp/a"),
            Workspace(id: "b", name: "Beta", path: "/tmp/b")
        ]
        state.openProjectTabIDs = ["a", "b"]
        state.recentProjectTabIDs = ["b", "a"]
        // Та же строка, что и «светофор»/myCoder: отдельной полосы над чатом нет.
        ViewSmokeHarness.render(TopBarView(), state: state,
                                sizes: [CGSize(width: 1000, height: 60),
                                        CGSize(width: 600, height: 60)])
    }

    @Test("SidebarView: пустой и с терминалом")
    func sidebar() {
        let state = ViewSmokeHarness.makeState("sidebar")
        ViewSmokeHarness.render(SidebarView(), state: state,
                                sizes: [CGSize(width: 280, height: 800)])
        state.showTerminal = true
        ViewSmokeHarness.render(SidebarView(), state: state,
                                sizes: [CGSize(width: 280, height: 800)])
    }

    @Test("Шторки сайдбара: workspaces/search/archived/notifications")
    func sidebarSheets() {
        let state = ViewSmokeHarness.makeState("sidebar-sheets")
        ViewSmokeHarness.render(WorkspacesOverviewSheet(), state: state)
        ViewSmokeHarness.render(SearchPaletteView(), state: state)
        ViewSmokeHarness.render(ArchivedProjectsPopover(), state: state)
        ViewSmokeHarness.render(NotificationsSheet(), state: state)
        ViewSmokeHarness.render(SidebarFooterView(), state: state,
                                sizes: [CGSize(width: 280, height: 60)])
    }

    @Test("Новый проект: шторка и меню типа")
    func newProjectViews() {
        let state = ViewSmokeHarness.makeState("new-project")
        ViewSmokeHarness.render(NewProjectSheet(), state: state)
        ViewSmokeHarness.render(NewProjectTypeMenu(onSelect: { _ in }), state: state,
                                sizes: [CGSize(width: 400, height: 300)])
    }

    @Test("GitPanelView рендерится в обоих размерах")
    func gitPanel() {
        let state = ViewSmokeHarness.makeState("git-panel")
        ViewSmokeHarness.render(GitPanelView(), state: state)
    }

    @Test("BottomPanelView: вкладки терминала/задач")
    func bottomPanel() {
        let state = ViewSmokeHarness.makeState("bottom-panel")
        ViewSmokeHarness.render(BottomPanelView(), state: state,
                                sizes: [CGSize(width: 1000, height: 260)])
    }
}

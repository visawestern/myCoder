import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие сайдбара рабочих областей, веб-провайдеров и меню
/// маршрутизации модели.
///
/// Входы: реальный `AppState` (тестовый дом UserDefaults) и `NSHostingView`;
/// веб-провайдеры поселяются в изолированном доме.
/// Выходы: исполненные `body`-цепочки и builder-замыкания каждого вью в двух
/// темах и двух размерах.
@MainActor
@Suite("Рендер: сайдбар, веб-провайдеры, маршрутизация", .serialized)
struct SidebarWebRoutingRenderTests {

    private func makeState() -> AppState {
        ViewSmokeHarness.makeState("sidebar-web")
    }

    // MARK: - Workspaces sidebar

    @Test("WorkspacesSectionHeader: свёрнутый и раскрытый раздел")
    func workspacesSectionHeader() {
        let state = makeState()
        state.workspacesSectionExpanded = false
        ViewSmokeHarness.render(WorkspacesSectionHeader(), state: state)
        state.workspacesSectionExpanded = true
        ViewSmokeHarness.render(WorkspacesSectionHeader(), state: state)
    }

    @Test("WorkspaceGridView: пусто, одна и несколько областей")
    func workspaceGridView() {
        let state = makeState()
        ViewSmokeHarness.render(WorkspaceGridView(workspaces: []), state: state)
        ViewSmokeHarness.render(
            WorkspaceGridView(workspaces: [Workspace(id: "w1", name: "MyCoder", path: "/tmp/a")]),
            state: state)
        ViewSmokeHarness.render(
            WorkspaceGridView(workspaces: [
                Workspace(id: "w1", name: "MyCoder", path: "/tmp/a", branch: "main"),
                Workspace(id: "w2", name: "Notes", path: "/tmp/b"),
                Workspace(id: "w3", name: "Длинное имя проекта для проверки переноса", path: "/tmp/c")
            ]),
            state: state)
    }

    @Test("SidebarActionRow: с ярлыком и без")
    func sidebarActionRow() {
        ViewSmokeHarness.renderStandalone(
            SidebarActionRow(icon: "plus", label: "Новый проект", shortcut: "⌘N", action: {}))
        ViewSmokeHarness.renderStandalone(
            SidebarActionRow(icon: "folder", label: "Открыть", action: {}))
    }

    @Test("WorkspaceSidebarSection: сессии, закрепление и выбор")
    func workspaceSidebarSection() {
        let state = makeState()
        let workspace = Workspace(id: "w1", name: "MyCoder", path: "/tmp/a", branch: "main")
        state.selectedWorkspace = workspace

        ViewSmokeHarness.render(
            WorkspaceSidebarSection(workspace: workspace, sessions: [],
                                    isPinned: false, startsExpanded: true),
            state: state)

        let sessions = [
            ChatSession(id: "s1", title: "Первый чат", directory: "/tmp/a"),
            ChatSession(id: "s2", title: "Второй чат с длинным названием", directory: "/tmp/a")
        ]
        state.selectedSession = sessions.first
        ViewSmokeHarness.render(
            WorkspaceSidebarSection(workspace: workspace, sessions: sessions,
                                    isPinned: true, startsExpanded: true),
            state: state)
        ViewSmokeHarness.render(
            WorkspaceSidebarSection(workspace: workspace, sessions: sessions,
                                    isPinned: false, startsExpanded: false),
            state: state)
    }

    @Test("NoProjectRow и BackgroundActivityIndicator")
    func noProjectAndActivity() {
        let state = makeState()
        ViewSmokeHarness.render(NoProjectRow(), state: state)
        state.selectedWorkspace = Workspace(id: "w1", name: "P", path: "/tmp/a")
        ViewSmokeHarness.render(NoProjectRow(), state: state)
        ViewSmokeHarness.renderStandalone(BackgroundActivityIndicator())
    }

    // MARK: - Web providers

    @Test("WebProvidersSection: пустой список в тестовом домене")
    func webProvidersSectionEmpty() {
        ViewSmokeHarness.render(WebProvidersSection(), state: makeState())
    }

    @Test("CustomModelEditor: пусто, добавление и удаление")
    func customModelEditor() {
        var config = WebProviderConfig(id: "w1", vendor: .kimi)
        config.manuallyAddedModels = ["kimi-k2"]
        let binding = Binding(get: { config }, set: { config = $0 })

        ViewSmokeHarness.renderStandalone(
            CustomModelEditor(config: binding, onSave: {}))
        config.manuallyAddedModels = []
        ViewSmokeHarness.renderStandalone(
            CustomModelEditor(config: binding, onSave: {}))
    }

    @Test("WebProviderLoginView: диалог подтверждения входа")
    func webProviderLoginView() {
        for vendor in WebChatVendor.allCases {
            ViewSmokeHarness.renderStandalone(
                WebProviderLoginView(config: WebProviderConfig(vendor: vendor),
                                     onConfirmed: {}))
        }
    }

    // MARK: - Model routing menu

    @Test("ModelRoutingMenu: без выбора, с сервером и с кастомом")
    func modelRoutingMenu() {
        let state = makeState()
        ViewSmokeHarness.render(ModelRoutingMenu(), state: state)

        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "m1": MimoProviderModel(id: "m1", variants: ["high": MimoModelVariant(reasoningEffort: "high")])
            ])
        ]
        state.selectedProviderID = "p1"
        ViewSmokeHarness.render(ModelRoutingMenu(), state: state)

        state.customProviders = [
            CustomProvider(id: "c1", name: "OpenAI", type: .openAI,
                           baseURL: "https://api.example.com", isEnabled: true, models: ["gpt-4o"])
        ]
        state.selectedProviderID = "c1"
        ViewSmokeHarness.render(ModelRoutingMenu(), state: state)
    }
}
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие строк сайдбара, пикера моделей визарда и нижней панели.
///
/// Входы: реальный `AppState` (тестовый дом UserDefaults) и `NSHostingView`.
/// Выходы: исполненные `body`-цепочки и builder-замыкания каждого вью в двух
/// темах и двух размерах.
@MainActor
@Suite("Рендер: сайдбар-строки, пикер моделей, нижняя панель", .serialized)
struct SidebarSpecPickerBottomPanelRenderTests {

    private func makeState() -> AppState {
        ViewSmokeHarness.makeState("sidebar-spec-bottom")
    }

    private func makeGroups() -> [SpecModelGroup] {
        func option(_ providerID: String, _ name: String, _ modelID: String,
                    free: Bool = true, reasoning: Bool? = nil,
                    contextWindow: Int? = 128_000) -> SpecModelOption {
            SpecModelOption(
                providerID: providerID, providerName: name, modelID: modelID,
                metadata: SpecModelMetadata(
                    source: .custom, displayName: modelID,
                    contextWindow: contextWindow, effectiveContextWindow: contextWindow ?? 128_000,
                    outputLimit: nil, effectiveOutputLimit: 8_192,
                    reasoning: reasoning, toolCall: true, plan: nil, vision: nil,
                    imageGeneration: nil, costInput: nil, costOutput: nil,
                    description: nil, isFree: free))
        }
        return [
            SpecModelGroup(providerID: "p1", providerName: "Serve", source: .custom,
                          models: [option("p1", "Serve", "m1"),
                                   option("p1", "Serve", "m2", reasoning: true,
                                          contextWindow: nil)]),
            SpecModelGroup(providerID: "l1", providerName: "Ollama", source: .local,
                          models: [option("l1", "Ollama", "qwen3")])
        ]
    }

    // MARK: - Sidebar rows

    @Test("ProjectlessChatRow: обычный и закреплённый чат без проекта")
    func projectlessChatRow() {
        let state = makeState()
        let session = ChatSession(id: "s1", title: "Standalone chat",
                                 directory: FileManager.default.temporaryDirectory.path)
        for isPinned in [false, true] {
            let node = SidebarProjectlessChatNode(id: session.id, title: session.title,
                                                  session: session, children: [], isPinned: isPinned)
            ViewSmokeHarness.render(ProjectlessChatRow(node: node), state: state)
        }
        state.selectedSession = session
        ViewSmokeHarness.render(
            ProjectlessChatRow(node: SidebarProjectlessChatNode(id: session.id,
                                                                title: session.title,
                                                                session: session,
                                                                children: [],
                                                                isPinned: false)),
            state: state)
    }

    @Test("SessionTaskRow: сессия с и без Git-сводки и цели")
    func sessionTaskRow() {
        let state = makeState()
        let workspace = Workspace(id: "w1", name: "MyCoder", path: "/tmp/a", branch: "main")
        state.selectedWorkspace = workspace

        let plain = ChatSession(id: "s1", title: "First chat", directory: "/tmp/a")
        ViewSmokeHarness.render(
            SessionTaskRow(session: plain, workspace: workspace,
                           groupColor: Color.mimo.brand),
            state: state)

        let summary = MimoSessionSummary(additions: 24, deletions: 7, files: 3)
        let busy = ChatSession(id: "s2", title: "Chat with git summary",
                              directory: "/tmp/a", branch: "main", gitSummary: summary,
                              modelID: "m1", providerID: "p1")
        ViewSmokeHarness.render(
            SessionTaskRow(session: busy, workspace: workspace,
                           groupColor: Color.mimo.success, isHovered: true),
            state: state)
        state.selectedSession = busy
        ViewSmokeHarness.render(
            SessionTaskRow(session: busy, workspace: workspace,
                           groupColor: Color.mimo.success),
            state: state)
    }

    // MARK: - SpecModelPicker

    @Test("SpecModelPicker: пустой выбор, выбор и несколько групп")
    func specModelPicker() {
        let provider = Binding(get: { "" }, set: { _ in })
        let model = Binding(get: { "" }, set: { _ in })
        ViewSmokeHarness.renderStandalone(
            SpecModelPicker(title: "Модель планировщика", hint: "Выберите модель",
                           groups: [], providerID: provider, modelID: model,
                           onManageModels: {}))

        let boundProvider = Binding(get: { "p1" }, set: { _ in })
        let boundModel = Binding(get: { "m1" }, set: { _ in })
        ViewSmokeHarness.renderStandalone(
            SpecModelPicker(title: "Модель планировщика", hint: "",
                           groups: makeGroups(), providerID: boundProvider,
                           modelID: boundModel, onManageModels: {}))

        let localProvider = Binding(get: { "l1" }, set: { _ in })
        let localModel = Binding(get: { "qwen3" }, set: { _ in })
        ViewSmokeHarness.renderStandalone(
            SpecModelPicker(title: "Модель кодера", hint: "Локальная модель",
                           groups: makeGroups(), providerID: localProvider,
                           modelID: localModel, onManageModels: {}))
    }

    // MARK: - Bottom panel

    @Test("BottomPanelView и BottomTabBar: терминал и цели")
    func bottomPanelView() {
        let state = makeState()
        ViewSmokeHarness.render(BottomPanelView(), state: state)
        state.showTerminal = true
        ViewSmokeHarness.render(BottomPanelView(), state: state)

        let tab = Binding(get: { 0 }, set: { _ in })
        ViewSmokeHarness.renderStandalone(
            BottomTabBar(selectedTab: tab, onClose: {}).environmentObject(state))
        let active = Binding(get: { 2 }, set: { _ in })
        ViewSmokeHarness.renderStandalone(
            BottomTabBar(selectedTab: active, onClose: {}).environmentObject(state))

        for title in ["Terminal", "План", "Цель"] {
            let selected = Binding(get: { 0 }, set: { _ in })
            ViewSmokeHarness.renderStandalone(
                BottomTabButton(title: title, icon: "terminal", tag: 0,
                                selectedTag: selected))
        }
    }
}
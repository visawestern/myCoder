import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие настроек: общие, модели/провайдеры, хранилище (+ раздел
/// администратора проектов с архивными/сиротами), локальные провайдеры и
/// команды.
///
/// Входы: реальный `AppState` (тестовый дом UserDefaults) и `NSHostingView`;
/// локальные/веб-провайдеры поселяются в изолированном доме.
/// Выходы: исполненные `body`-цепочки и builder-замыкания каждого вью в двух
/// темах и двух размерах.
@MainActor
@Suite("Рендер: настройки", .serialized)
struct SettingsViewsRenderTests {

    private func richState(_ label: String = #function) -> AppState {
        let state = ViewSmokeHarness.makeState(#function)
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "m1": MimoProviderModel(id: "m1", variants: ["high": MimoModelVariant(reasoningEffort: "high")])
            ])
        ]
        state.customProviders = [
            CustomProvider(id: "c1", name: "OpenAI Compatible", type: .openAI,
                           baseURL: "https://api.example.com", isEnabled: true, models: ["gpt-4o"])
        ]
        LocalProviderLogic.save([
            LocalProviderConfig(id: "l1", kind: .ollama, name: "Ollama local",
                                port: 11434, isEnabled: true, models: ["qwen3"])
        ], defaults: state.defaults)
        WebProviderStore.save([
            WebProviderConfig(id: "w1", vendor: .kimi, loginConfirmedAt: Date()),
            WebProviderConfig(id: "w2", vendor: .qwen)
        ], defaults: state.defaults)
        return state
    }

    // MARK: - General

    @Test("GeneralSettingsView: каждый язык и тема")
    func generalSettings() {
        let state = ViewSmokeHarness.makeState()
        // Язык пишем в настройки состояния (updateSettings), НЕ в
        // LocalizationRuntime: иначе соседние suites, сверяющие локализованные
        // сообщения (QuotaGate), видят чужой язык из-за гонки.
        for language in AppLanguage.allCases {
            state.updateSettings { $0.language = language.rawValue }
            #expect(state.appLanguage == language)
            ViewSmokeHarness.render(GeneralSettingsView(), state: state)
        }
    }

    @Test("GeneralSettingsView: уровни логов info/debug")
    func generalSettingsLogLevels() {
        let state = ViewSmokeHarness.makeState()
        for level in AppSettings.LogLevel.allCases {
            state.updateSettings { $0.logLevel = level }
            #expect(state.settings.logLevel == level)
            ViewSmokeHarness.render(GeneralSettingsView(), state: state)
        }
    }

    // MARK: - Model settings
    @Test("ModelSettingsView: пусто и с провайдерами всех типов")
    func modelSettingsView() {
        for width in [520.0, 900.0] {
            ViewSmokeHarness.render(ModelSettingsView(availableWidth: width),
                                    state: ViewSmokeHarness.makeState())
            ViewSmokeHarness.render(ModelSettingsView(availableWidth: width),
                                    state: richState())
        }
    }

    @Test("ProvidersSettingsView: фильтр пустой и непустой")
    func providersSettingsView() {
        let state = ViewSmokeHarness.makeState()
        ViewSmokeHarness.render(ProvidersSettingsView(), state: state)
        ViewSmokeHarness.render(ProvidersSettingsView(), state: richState())
    }

    // MARK: - Local providers

    @Test("LocalProvidersSection: без провайдеров, с конфигом и карточкой")
    func localProvidersSection() {
        let state = ViewSmokeHarness.makeState()
        ViewSmokeHarness.render(LocalProvidersSection(), state: state)

        let config = LocalProviderConfig(id: "l1", kind: .ollama, name: "Ollama",
                                         port: 11434, isEnabled: true, models: ["qwen3"])
        ViewSmokeHarness.renderStandalone(
            LocalProviderRow(config: config, onRemove: {}, onToggle: { _ in },
                             onSelect: { _ in }, onUpdate: { _ in },
                             onPassword: { _, _ in }).environmentObject(state))
        for kind in LocalProviderKind.allCases {
            ViewSmokeHarness.renderStandalone(
                LocalProviderCard(kind: kind, isAdded: false, onAdd: {}))
            ViewSmokeHarness.renderStandalone(
                LocalProviderCard(kind: kind, isAdded: true, onAdd: {}))
        }
    }

    // MARK: - Storage

    @Test("StorageSettingsView: пустой реестр и с проектами/архивом/сиротами")
    func storageSettingsView() {
        let state = ViewSmokeHarness.makeState()
        ViewSmokeHarness.render(StorageSettingsView(), state: state)

        state.projectRegistryEntries = [
            ProjectRegistryEntry(path: "/tmp/active-project", name: "Active"),
            ProjectRegistryEntry(path: "/tmp/archived-project", name: "Archived",
                                 archivedAt: Date()),
            // «Сирота»: путь не совпадает с каноническим id проекта.
            ProjectRegistryEntry(path: "/tmp/orphaned-project", name: "Orphan")
        ]
        state.workspaces = [Workspace(id: "ws1", name: "Active", path: "/tmp/active-project")]
        ViewSmokeHarness.render(StorageSettingsView(), state: state)
    }

    @Test("StorageSettingsView: живой проект (не сирота) с моделью и провайдером")
    func storageWithLiveProject() throws {
        // Рабочий проект существует на диске — orphanRow не показывается,
        // projectRow рендерится с назначенной моделью/провайдером.
        let project = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-storage-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }

        let state = ViewSmokeHarness.makeState("storage-live")
        state.projectRegistryEntries = [
            ProjectRegistryEntry(path: project.path, name: "Live",
                                 defaultProviderID: "p1", defaultModelID: "m1"),
            ProjectRegistryEntry(path: project.path + "-ghost", name: "Ghost",
                                 defaultProviderID: "p2", defaultModelID: "m2")
        ]
        state.selectedWorkspace = Workspace(id: "ws1", name: "Live", path: project.path)
        ViewSmokeHarness.render(StorageSettingsView(), state: state)
    }

    // MARK: - Commands

    @Test("CommandsSettingsView: пустой список")
    func commandsSettingsView() {
        ViewSmokeHarness.render(CommandsSettingsView(),
                                state: ViewSmokeHarness.makeState())
    }
}
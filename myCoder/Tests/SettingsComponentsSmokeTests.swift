import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие компонент настроек, которые появляются только при данных:
/// провайдеры, локальные серверы, MCP, скиллы, LSP, команды, хранилище,
/// использование и квоты. Вью настоящие; биндинги — константы.
@MainActor
@Suite("View smoke: компоненты настроек")
struct SettingsComponentsSmokeTests {

    private func customProvider() -> CustomProvider {
        CustomProvider(id: "c1", name: "Custom", type: .openAI,
                       baseURL: "https://api.example.com/v1", apiKey: "k",
                       isEnabled: true, models: ["m1", "m2"], acpEnabled: false)
    }

    @Test("APIKeyListEditorView: один ключ, пул, пустой")
    func apiKeyEditor() {
        let state = ViewSmokeHarness.makeState("api-keys")
        ViewSmokeHarness.render(
            APIKeyListEditorView(keys: .constant(["key-1"])),
            state: state, sizes: [CGSize(width: 420, height: 120)])
        ViewSmokeHarness.render(
            APIKeyListEditorView(keys: .constant(["key-1", "key-2", "key-3"]),
                                 onCommit: {}),
            state: state, sizes: [CGSize(width: 420, height: 200)])
        ViewSmokeHarness.render(
            APIKeyListEditorView(keys: .constant([])),
            state: state, sizes: [CGSize(width: 420, height: 80)])
    }

    @Test("LocalProviderCard: добавлен и не добавлен")
    func localProviderCard() {
        let state = ViewSmokeHarness.makeState("local-card")
        for kind in LocalProviderKind.allCases {
            ViewSmokeHarness.render(
                LocalProviderCard(kind: kind, isAdded: true, onAdd: {}),
                state: state, sizes: [CGSize(width: 420, height: 120)])
            ViewSmokeHarness.render(
                LocalProviderCard(kind: kind, isAdded: false, onAdd: {}),
                state: state, sizes: [CGSize(width: 420, height: 120)])
        }
    }

    @Test("LocalProviderRow: включён, выключен, с моделями")
    func localProviderRow() {
        let state = ViewSmokeHarness.makeState("local-row")
        var config = LocalProviderConfig(kind: .ollama, name: "Local Ollama",
                                         models: ["llama3", "qwen2"], username: "user")
        ViewSmokeHarness.render(
            LocalProviderRow(config: config, onRemove: {}, onToggle: { _ in },
                             onSelect: { _ in }, onUpdate: { _ in },
                             onPassword: { _, _ in }),
            state: state, sizes: [CGSize(width: 600, height: 400)])
        config.isEnabled = false
        config.models = []
        ViewSmokeHarness.render(
            LocalProviderRow(config: config, onRemove: {}, onToggle: { _ in },
                             onSelect: { _ in }, onUpdate: { _ in },
                             onPassword: { _, _ in }),
            state: state, sizes: [CGSize(width: 600, height: 300)])
    }

    @Test("CustomProviderCard: подключён и без ключа")
    func customProviderCard() {
        let state = ViewSmokeHarness.makeState("custom-card")
        state.customProviders = [customProvider()]
        ViewSmokeHarness.render(CustomProviderCard(provider: customProvider()),
                                state: state, sizes: [CGSize(width: 600, height: 300)])
        var disabled = customProvider()
        disabled.isEnabled = false
        disabled.models = []
        ViewSmokeHarness.render(CustomProviderCard(provider: disabled),
                                state: state, sizes: [CGSize(width: 600, height: 300)])
    }

    @Test("ProviderRowView и ProviderCountChip")
    func providerRow() {
        let state = ViewSmokeHarness.makeState("provider-row")
        ViewSmokeHarness.render(
            ProviderRowView(option: ProviderOption(id: "p1", name: "Server",
                                                   isCustom: false, isConnected: true)),
            state: state, sizes: [CGSize(width: 600, height: 240)])
        ViewSmokeHarness.render(
            ProviderRowView(option: ProviderOption(id: "c1", name: "Custom",
                                                   isCustom: true, isConnected: false)),
            state: state, sizes: [CGSize(width: 600, height: 240)])
        ViewSmokeHarness.render(
            ProviderCountChip(title: "Провайдеры", count: 3),
            state: state, sizes: [CGSize(width: 200, height: 40)])
    }

    @Test("ModelDetailSpoiler и ModelParameterSpoiler")
    func modelSpoilers() {
        let state = ViewSmokeHarness.makeState("model-spoilers")
        let meta = MimoProviderModel(id: "m1", name: "Model 1")
        ViewSmokeHarness.render(
            ModelDetailSpoiler(modelID: "m1", providerID: "p1", meta: meta),
            state: state, sizes: [CGSize(width: 600, height: 300)])
        ViewSmokeHarness.render(
            ModelDetailSpoiler(modelID: "m2", providerID: "p1", meta: nil),
            state: state, sizes: [CGSize(width: 600, height: 200)])
        ViewSmokeHarness.render(
            ModelParameterSpoiler(modelID: "m1", meta: meta, providerID: "p1"),
            state: state, sizes: [CGSize(width: 600, height: 200)])
    }

    @Test("AddProviderSheet: открыт и закрыт")
    func addProviderSheet() {
        let state = ViewSmokeHarness.makeState("add-provider")
        ViewSmokeHarness.render(
            AddProviderSheet(isPresented: .constant(true),
                             name: .constant("Новый"),
                             type: .constant(.openAI),
                             url: .constant("https://api.example.com/v1"),
                             keys: .constant(["key"])),
            state: state, sizes: [CGSize(width: 560, height: 520)])
        ViewSmokeHarness.render(
            AddProviderSheet(isPresented: .constant(false),
                             name: .constant(""),
                             type: .constant(.anthropic),
                             url: .constant(""),
                             keys: .constant([])),
            state: state, sizes: [CGSize(width: 560, height: 400)])
    }

    @Test("InstalledMCPRow: stdio и http, включён/выключен")
    func mcpRows() {
        let state = ViewSmokeHarness.makeState("mcp-rows")
        ViewSmokeHarness.render(
            InstalledMCPRow(server: MCPServerEntry(id: "m1", name: "fs",
                                                   command: "npx",
                                                   isEnabled: true,
                                                   args: ["-y", "server"]),
                            onChanged: {}),
            state: state, sizes: [CGSize(width: 640, height: 120)])
        ViewSmokeHarness.render(
            InstalledMCPRow(server: MCPServerEntry(id: "m2", name: "remote",
                                                   command: nil,
                                                   isEnabled: false,
                                                   url: "https://mcp.example.com"),
                            onChanged: {}),
            state: state, sizes: [CGSize(width: 640, height: 120)])
    }

    @Test("InstalledSkillRow: с записью реестра и без")
    func skillRows() {
        let state = ViewSmokeHarness.makeState("skill-rows")
        let skill = SkillEntry(id: "s1", name: "TDD", path: "/tmp/skills/tdd",
                               source: "mimo")
        ViewSmokeHarness.render(
            InstalledSkillRow(skill: skill,
                              record: InstalledSkillRecord(id: "s1", version: "1.2.0",
                                                           installedAt: Date(),
                                                           source: "mimo",
                                                           isEnabled: true,
                                                           path: skill.path),
                              onChanged: {}),
            state: state, sizes: [CGSize(width: 640, height: 120)])
        ViewSmokeHarness.render(
            InstalledSkillRow(skill: skill, record: nil, onChanged: {}),
            state: state, sizes: [CGSize(width: 640, height: 120)])
        ViewSmokeHarness.render(
            InstalledSkillRow(skill: skill,
                              record: InstalledSkillRecord(id: "s1", version: "0.1",
                                                           installedAt: Date(),
                                                           source: "cursor",
                                                           isEnabled: false,
                                                           path: skill.path),
                              onChanged: {}),
            state: state, sizes: [CGSize(width: 640, height: 120)])
    }

    @Test("LSPServerRowView: включён и выключен")
    func lspRows() {
        let state = ViewSmokeHarness.makeState("lsp-rows")
        let enabled = LSPServerRow(id: "l1", name: "swift-lsp", command: "sourcekit-lsp",
                                   args: ["--stdio"], languages: ["swift"],
                                   isEnabled: true, isCustom: false)
        ViewSmokeHarness.render(
            LSPServerRowView(row: .constant(enabled), onChanged: {}),
            state: state, sizes: [CGSize(width: 640, height: 120)])
        let custom = LSPServerRow(id: "l2", name: "my-lsp", command: "my-lsp",
                                  args: [], languages: ["python"],
                                  isEnabled: false, isCustom: true)
        ViewSmokeHarness.render(
            LSPServerRowView(row: .constant(custom), onChanged: {}),
            state: state, sizes: [CGSize(width: 640, height: 120)])
    }

    @Test("CommandEditorSheet: новый и редактирование")
    func commandEditor() {
        let state = ViewSmokeHarness.makeState("command-editor")
        ViewSmokeHarness.render(
            CommandEditorSheet(model: CommandEditorModel(), onSaved: {}),
            state: state, sizes: [CGSize(width: 560, height: 480)])
        let existing = CommandEntry(id: "review", name: "review",
                                    path: "/tmp/commands/review.md")
        ViewSmokeHarness.render(
            CommandEditorSheet(model: CommandEditorModel(existing: existing), onSaved: {}),
            state: state, sizes: [CGSize(width: 560, height: 480)])
    }

    @Test("StorageStatView и UsageStatCard")
    func statCards() {
        let state = ViewSmokeHarness.makeState("stat-cards")
        ViewSmokeHarness.render(
            StorageStatView(title: "Чаты", value: "12", icon: "bubble.left"),
            state: state, sizes: [CGSize(width: 240, height: 60)])
        ViewSmokeHarness.render(
            UsageStatCard(title: "Токены", value: "1 234", icon: "number"),
            state: state, sizes: [CGSize(width: 240, height: 120)])
        ViewSmokeHarness.render(
            UsageStatCard(title: "Стоимость", value: "$1.23",
                          subtitle: "за неделю", icon: "dollarsign"),
            state: state, sizes: [CGSize(width: 240, height: 140)])
    }

    @Test("QuotaStatusView рендерится для провайдера")
    func quotaStatus() {
        let state = ViewSmokeHarness.makeState("quota")
        ViewSmokeHarness.render(QuotaStatusView(providerID: "p1", gate: state.environment.quotaGate),
                                state: state, sizes: [CGSize(width: 320, height: 120)])
        ViewSmokeHarness.render(QuotaStatusView(providerID: "", gate: state.environment.quotaGate),
                                state: state, sizes: [CGSize(width: 320, height: 80)])
    }

    @Test("Настройки с данными: Storage, Usage, Providers, Skills, MCP, LSP")
    func settingsTabsWithData() {
        let state = ViewSmokeHarness.makeState("settings-data")
        state.customProviders = [customProvider()]
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Provider 1",
                                 models: ["m1": MimoProviderModel(id: "m1", name: "Model 1")]),
        ]
        for tab in [SettingsTab.storage, .usage, .providers, .modelSettings,
                    .skills, .mcpServers, .lspServers, .plugins, .commands,
                    .indexing, .general, .codePreview] {
            state.settingsTab = tab
            ViewSmokeHarness.render(SettingsView(), state: state,
                                    sizes: [CGSize(width: 1100, height: 800)],
                                    schemes: [.dark])
        }
    }
}

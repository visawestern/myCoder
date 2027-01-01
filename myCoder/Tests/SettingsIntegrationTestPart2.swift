import Testing
import Foundation
import SwiftUI
@testable import myCoder
import MyCoderTestSupport
import MyCoderStorageTestSupport

@MainActor
@Suite("SET-05 MCP Tab")
struct MCPTabTests {

    @Test("MCPServerEntry is identifiable by id")
    func mcpEntryIdentifiable() {
        let s = MCPServerEntry(id: "server-1", name: "My Server", command: "python server.py", isEnabled: true)
        #expect(s.id == "server-1")
        #expect(s.name == "My Server")
        #expect(s.command == "python server.py")
        #expect(s.isEnabled == true)
    }

    @Test("MCPServerEntry supports disabled state")
    func mcpEntryDisabled() {
        let s = MCPServerEntry(id: "s1", name: "Off", command: nil, isEnabled: false)
        #expect(s.isEnabled == false)
        #expect(s.command == nil)
    }

    @Test("AgentResourcesLoader.filterEntries filters by name")
    func filterEntriesByName() {
        let entries = [
            MCPServerEntry(id: "s1", name: "Filesystem", command: "npx", isEnabled: true),
            MCPServerEntry(id: "s2", name: "Database", command: "db", isEnabled: true)
        ]
        let result = AgentResourcesLoader.filterEntries(entries, query: "Filesystem") { $0.name }
        #expect(result.count == 1)
        #expect(result[0].id == "s1")
    }

    @Test("AgentResourcesLoader.filterEntries respects case insensitivity")
    func filterEntriesCaseInsensitive() {
        let entries = [
            MCPServerEntry(id: "s1", name: "Filesystem", command: "npx", isEnabled: true)
        ]
        #expect(AgentResourcesLoader.filterEntries(entries, query: "filesystem") { $0.name }.count == 1)
        #expect(AgentResourcesLoader.filterEntries(entries, query: "FILESYSTEM") { $0.name }.count == 1)
    }

    @Test("AgentResourcesLoader.loadMCPServers returns empty for missing file")
    func loadMCPServersEmpty() {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        #expect(AgentResourcesLoader.loadMCPServers(homeDirectory: tempHome).isEmpty)
    }
}

// MARK: - SET-06: Plugins Tab

@MainActor
@Suite("SET-06 Plugins Tab")
struct PluginsTabTests {

    @Test("PluginEntry is identifiable by id")
    func pluginEntryIdentifiable() {
        let p = PluginEntry(id: "plugin-1", name: "Test Plugin", isEnabled: true, path: "/path/to/plugin")
        #expect(p.id == "plugin-1")
        #expect(p.name == "Test Plugin")
        #expect(p.isEnabled == true)
        #expect(p.path == "/path/to/plugin")
    }

    @Test("AgentResourcesLoader.loadPlugins returns empty for non-existent directory")
    func loadPluginsEmpty() {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        #expect(AgentResourcesLoader.loadPlugins(homeDirectory: tempHome).isEmpty)
    }
}

// MARK: - SET-07: Commands Tab

@MainActor
@Suite("SET-07 Commands Tab")
struct CommandsTabTests {

    @Test("CommandEntry is identifiable by id")
    func commandEntryIdentifiable() {
        let c = CommandEntry(id: "cmd-1", name: "test-command", path: "/path/to/test-command.md")
        #expect(c.id == "cmd-1")
        #expect(c.name == "test-command")
        #expect(c.path == "/path/to/test-command.md")
    }

    @Test("AgentResourcesLoader.loadCommands returns empty for non-existent directory")
    func loadCommandsEmpty() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        #expect(try AgentResourcesLoader.loadCommands(homeDirectory: tempHome, state: state).isEmpty)
    }
}

// MARK: - SET-08: Remote Connection Sheet

@MainActor
@Suite("SET-08 Remote Connection")
struct RemoteConnectionTests {

    @Test("AppState has showRemoteConnection property defaulting to false")
    func showRemoteConnectionDefault() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.showRemoteConnection == false)
    }

    @Test("RemoteConnectionSheet uses AppState serverHost and serverPort")
    func remoteConnectionUsesAppStateDefaults() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.serverHost == "127.0.0.1")
        #expect(state.serverPort == 4096)
    }

    @Test("RemoteConnectionSheet can modify host and port")
    func remoteConnectionModifiable() {
        let state = AppState(defaults: TestDefaults(#function))
        state.serverHost = "192.168.1.100"
        state.serverPort = 8080
        #expect(state.serverHost == "192.168.1.100")
        #expect(state.serverPort == 8080)
    }

    private final class OwnedUnavailableServe: URLProtocol, @unchecked Sendable {
        static let receipts = SendableBox<[String]>([])
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.receipts.mutate { $0.append((request.httpMethod ?? "") + " " + (request.url?.absoluteString ?? "")) }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }

    @Test("connectToServe updates host and port before an owned failed health request")
    func connectToServeUpdatesHostAndPort() async throws {
        let credentials = try OwnedProviderCredentialFixture()
        let defaults = TestDefaults(#function)
        defer { defaults.removeDomain() }
        let state = AppState(defaults: defaults, databaseBridge: credentials.bridge)
        state.serverHost = "original"
        state.serverPort = 1234
        let host = "settings-serve-fixture.invalid"
        OwnedUnavailableServe.receipts.set([])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OwnedUnavailableServe.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        await state.connectToServeUsingSession(hostname: host, port: 9999, session: session)
        #expect(OwnedUnavailableServe.receipts.value == ["GET http://settings-serve-fixture.invalid:9999/global/health"])
        #expect(!state.serverConnected)
        #expect(state.serverHost == host)
        #expect(state.serverPort == 9999)
    }
}

// MARK: - Settings Tab Navigation

@MainActor
@Suite("Settings Tab Navigation")
struct SettingsTabNavigationTests {

    @Test("SettingsTab raw enum keeps the back-compat .modelSettings case (deep links / stored tab)")
    func settingsTabAllCases() {
        // `.modelSettings` is kept for back-compat but must NEVER be in the
        // visible tab list: the plan (Раздел 1 Блок 3) merged Model settings
        // into a single Providers tab, and SettingsView renders only
        // `SettingsTab.visibleCases`. LSP Servers was added as a visible tab
        // (директива 2026-11-08); Agent was split out of Indexing
        // (директива владельца 2026-12-14: оркестратор не в индексации),
        // so visible count is now 12.
        #expect(SettingsTab.allCases.count == 13)
        #expect(SettingsTab.allCases.contains(.modelSettings))
    }

    @Test("the visible tab list is the consolidated 12-tab Providers set, no Model settings")
    func settingsTabVisibleList() {
        #expect(SettingsTab.visibleCases.count == 12)
        #expect(!SettingsTab.visibleCases.contains(.modelSettings))
        let expected: [SettingsTab] = [
            .general, .codePreview, .providers, .skills,
            .mcpServers, .lspServers, .plugins, .commands, .indexing,
            .agent, .storage, .usage
        ]
        #expect(SettingsTab.visibleCases == expected)
    }

    @Test("Оркестратор и режимы контекста живут в Agent, а не в Indexing (owner 2026-12-14)")
    func orchestratorNotInIndexing() throws {
        #expect(ContextConfigurationPane.forTab(.indexing) == .indexing)
        guard case .agent(let rows)? = ContextConfigurationPane.forTab(.agent) else {
            Issue.record("The mode chooser belongs on the Agent tab")
            return
        }
        #expect(rows.map(\.mode) == [.normal, .pointContext, .orchestrator])
    }

    @Test("SettingsTab each case has unique id matching rawValue")
    func settingsTabIDs() {
        for tab in SettingsTab.allCases {
            #expect(tab.id == tab.rawValue)
        }
    }

    @Test("SettingsTab icons are non-empty for all cases")
    func settingsTabIcons() {
        for tab in SettingsTab.allCases {
            #expect(!tab.icon.isEmpty, "SettingsTab \(tab.rawValue) must have a non-empty icon")
        }
    }

    @Test("SettingsTab icons match expected values")
    func settingsTabIconValues() {
        #expect(SettingsTab.general.icon == "gearshape")
        #expect(SettingsTab.modelSettings.icon == "cpu")
        #expect(SettingsTab.skills.icon == "wand.and.stars")
        #expect(SettingsTab.mcpServers.icon == "server.rack")
        #expect(SettingsTab.plugins.icon == "puzzlepiece")
        #expect(SettingsTab.commands.icon == "terminal")
    }

    @Test("AppState settingsTab defaults to general")
    func settingsTabDefault() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.settingsTab == .general)
    }

    @Test("AppState settingsTab can be changed")
    func settingsTabChangeable() {
        let state = AppState(defaults: TestDefaults(#function))
        for tab in SettingsTab.allCases {
            state.settingsTab = tab
            #expect(state.settingsTab == tab)
        }
    }

    @Test("AppState openSkillsSettings sets tab to skills and shows settings")
    func openSkillsSettings() {
        let state = AppState(defaults: TestDefaults(#function))
        state.settingsTab = .general
        state.showSettings = false
        state.openSkillsSettings()
        #expect(state.settingsTab == .skills)
        #expect(state.showSettings == true)
    }

    @Test("AppLocalization settingsTabName returns non-empty string for all tabs in both languages")
    func settingsTabNameAllLanguages() {
        for tab in SettingsTab.allCases {
            let english = AppLocalization.settingsTabName(tab, language: .english)
            #expect(!english.isEmpty, "English name for \(tab.rawValue) must be non-empty")

            let russian = AppLocalization.settingsTabName(tab, language: .russian)
            #expect(!russian.isEmpty, "Russian name for \(tab.rawValue) must be non-empty")
        }
    }
}

// MARK: - AppState Integration

@MainActor
@Suite("AppState Settings Integration", .serialized)
struct AppStateSettingsIntegrationTests {

    @Test("AppState init loads settings from UserDefaults")
    func appStateLoadsSettings() {
        let state = AppState(defaults: TestDefaults(#function))
        // settings property should be populated (value depends on UserDefaults state from concurrent tests)
        #expect(state.settings.codeFontSize >= 8)
        #expect(state.settings.zoom.fontScale > 0)
    }

    @Test("AppState updateSettings mutates and persists")
    func appStateUpdateSettings() {
        let state = AppState(defaults: TestDefaults(#function))
        state.updateSettings { $0.zoom = .larger }
        #expect(state.settings.zoom == .larger)
        state.updateSettings { $0.zoom = .smaller }
        #expect(state.settings.zoom == .smaller)
    }

    @Test("AppState persists its own injected settings without changing an independently owned suite")
    func appStateSettingsUseInjectedDefaults() throws {
        let defaults = TestDefaults("settings-injected")
        let peer = TestDefaults("settings-injected-peer")
        defer {
            defaults.removeDomain()
            peer.removeDomain()
        }
        var stored = AppSettings()
        stored.language = "Russian"
        stored.save(to: defaults)
        var peerSettings = AppSettings()
        peerSettings.language = "English"
        peerSettings.lightCodeTheme = "peer-theme-\(UUID().uuidString)"
        peerSettings.save(to: peer)

        let credentials = try OwnedProviderCredentialFixture()
        let bridge = credentials.bridge
        let state = AppState(defaults: defaults, databaseBridge: bridge)
        #expect(state.settings.language == "Russian")

        let marker = "theme-marker-\(UUID().uuidString)"
        state.updateSettings { $0.lightCodeTheme = marker }
        #expect(AppSettings.load(from: defaults).lightCodeTheme == marker)
        #expect(AppSettings.load(from: defaults).language == "Russian")
        #expect(AppSettings.load(from: peer).lightCodeTheme == peerSettings.lightCodeTheme)
        #expect(AppSettings.load(from: peer).language == "English")
        let reopened = AppState(defaults: defaults, databaseBridge: bridge)
        #expect(reopened.settings.lightCodeTheme == marker)
    }

    @Test("AppState setLanguage updates settings language")
    func appStateSetLanguage() {
        // Own empty suite: settings start at their defaults and the change
        // below never reaches `.standard` or another test.
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.settings.language == "English")
        #expect(state.appLanguage == .english, "Expected default language to be English, got \(state.appLanguage.rawValue)")
        
        state.setLanguage(.russian)
        #expect(state.appLanguage == .russian)
        #expect(state.settings.language == "Russian")
    }

    @Test("AppState appTheme is a valid AppTheme value")
    func appStateAppThemeDefault() {
        let state = AppState(defaults: TestDefaults(#function))
        // The exact theme depends on UserDefaults (may be set by concurrent tests)
        #expect(AppTheme.allCases.contains(state.appTheme))
    }

    @Test("AppState providerOptions is empty when no providers are configured")
    func appStateProviderOptionsEmpty() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.providerOptions.isEmpty)
    }

    @Test("AppState providerOptions includes enabled custom providers only")
    func appStateProviderOptionsWithCustom() {
        let state = AppState(defaults: TestDefaults(#function))
        state.customProviders = [
            CustomProvider(id: "c1", name: "Test", type: .openAI, baseURL: "https://test.com", isEnabled: true),
            CustomProvider(id: "c2", name: "Disabled", type: .openAI, baseURL: "https://test.com", isEnabled: false)
        ]
        #expect(state.providerOptions.count == 1)
        #expect(state.providerOptions.contains { $0.id == "c1" })
        #expect(!state.providerOptions.contains { $0.id == "c2" })
    }

    @Test("AppState selectProvider sets selectedProviderID and updates UserDefaults")
    func appStateSelectProvider() {
        let state = AppState(defaults: TestDefaults(#function))
        state.customProviders = [
            CustomProvider(id: "c1", name: "Test", type: .openAI, baseURL: "https://test.com", isEnabled: true, models: ["model-x"])
        ]
        state.selectProvider("c1")
        #expect(state.selectedProviderID == "c1")
        #expect(state.defaults.string(forKey: "com.mycoder.selectedProviderID") == "c1")
        #expect(state.defaults.string(forKey: "com.mycoder.preferredProviderID") == "c1")
    }

    @Test("AppState selectProvider without persistence updates in-memory state")
    func appStateSelectProviderNoPersist() {
        let state = AppState(defaults: TestDefaults(#function))
        state.customProviders = [
            CustomProvider(id: "c1", name: "Test", type: .openAI, baseURL: "https://test.com", isEnabled: true, models: ["model-x"])
        ]
        state.selectProvider("c1", persistPreference: false)
        // In-memory selectedProviderID is always updated
        #expect(state.selectedProviderID == "c1")
    }

    @Test("AppState selectProvider resolves model from local provider list instead of blanking")
    func appStateSelectProviderLocalResolvesModel() {
        let defaults = TestDefaults("test-local-select")
        let cfg = LocalProviderConfig(id: "oc-test", kind: .strata, host: "127.0.0.1", port: 4096,
                                      models: ["big-pickle", "x-free"])
        LocalProviderLogic.save([cfg], defaults: defaults)
        let state = AppState(defaults: defaults)
        state.selectProvider("oc-test", persistPreference: false)
        #expect(state.selectedProviderID == "oc-test")
        // Must come from the local list — cascade knows nothing about locals.
        #expect(state.selectedModel == "big-pickle")
    }

    @Test("AppState refreshLocalModels persists fetched list and reconciles selection")
    func appStateRefreshLocalModels() async {
        let defaults = TestDefaults("test-local-refresh")
        let cfg = LocalProviderConfig(id: "oc-test", kind: .strata, host: "127.0.0.1", port: 4096,
                                      models: ["stale-only"])
        LocalProviderLogic.save([cfg], defaults: defaults)
        let state = AppState(defaults: defaults)
        state.selectedModel = "stale-only"
        state.selectedProviderID = "oc-test"
        await state.refreshLocalModels("oc-test", fetch: { _ in ["big-pickle", "x-free"] })
        let reloaded = LocalProviderLogic.load(defaults: defaults).first(where: { $0.id == "oc-test" })
        #expect(reloaded?.models == ["big-pickle", "x-free"])
        #expect(state.selectedModel == "big-pickle")
        #expect(state.providerModelLoadMessage(for: "oc-test")?.contains("2") == true)
    }

    @Test("AppState refreshLocalModels keeps selection when fetch fails")
    func appStateRefreshLocalModelsKeepsOnFailure() async {
        let defaults = TestDefaults("test-local-refresh-fail")
        let cfg = LocalProviderConfig(id: "oc-test", kind: .strata, host: "127.0.0.1", port: 4096,
                                      models: ["big-pickle"])
        LocalProviderLogic.save([cfg], defaults: defaults)
        let state = AppState(defaults: defaults)
        state.selectedModel = "big-pickle"
        await state.refreshLocalModels("oc-test", fetch: { _ in nil })
        let reloaded = LocalProviderLogic.load(defaults: defaults).first(where: { $0.id == "oc-test" })
        #expect(reloaded?.models == ["big-pickle"])
        #expect(state.selectedModel == "big-pickle")
    }

    @Test("AppState selectModel sets selectedModel only if model available")
    func appStateSelectModel() {
        let state = AppState(defaults: TestDefaults(#function))
        state.customProviders = [
            CustomProvider(id: "c1", name: "Test", type: .openAI, baseURL: "https://test.com", isEnabled: true, models: ["model-x", "model-y"])
        ]
        state.selectProvider("c1")
        state.selectModel("model-x")
        #expect(state.selectedModel == "model-x")

        // Selecting unavailable model should be no-op
        state.selectModel("model-z")
        #expect(state.selectedModel == "model-x")
    }

    @Test("AppState supportsToolcallForSelection defaults to true with no selection")
    func appStateSupportsToolcallDefault() {
        // When no model/provider is selected, capability gates default to true
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.supportsToolcallForSelection == true)
    }

    @Test("AppState addCustomProvider adds to list and saves")
    func appStateAddCustomProvider() throws {
        let credentials = try OwnedProviderCredentialFixture()
        let defaults = TestDefaults(#function)
        defer { defaults.removeDomain() }
        let state = AppState(defaults: defaults, databaseBridge: credentials.bridge)
        let provider = CustomProvider(
            id: "new-id",
            name: "New Provider",
            type: .openAI,
            baseURL: "https://new.test",
            apiKey: "",
            // The insertion test does not need real provider discovery.
            isEnabled: false
        )
        state.addCustomProvider(provider)
        #expect(state.customProviders.count == 1)
        #expect(state.customProviders[0].id == "new-id")
        #expect(state.customProviders[0].name == "New Provider")
    }

    @Test("AppState removeCustomProvider removes from list")
    func appStateRemoveCustomProvider() throws {
        let credentials = try OwnedProviderCredentialFixture()
        let defaults = TestDefaults(#function)
        defer { defaults.removeDomain() }
        let state = AppState(defaults: defaults, databaseBridge: credentials.bridge)
        state.saveProviderAPIKey(providerId: "a", apiKey: "fixture-first-key")
        state.saveProviderAPIKey(providerId: "b", apiKey: "fixture-second-key")
        state.customProviders = [
            CustomProvider(id: "a", name: "A", type: .openAI, baseURL: "https://a.test", isEnabled: false),
            CustomProvider(id: "b", name: "B", type: .openAI, baseURL: "https://b.test", isEnabled: false)
        ]
        let toRemove = state.customProviders[0]
        state.removeCustomProvider(toRemove)
        #expect(state.customProviders.count == 1)
        #expect(state.customProviders[0].id == "b")
        #expect(state.getProviderAPIKey(providerId: "a") == nil)
        #expect(state.getProviderAPIKey(providerId: "b") == "fixture-second-key")
    }

    @Test("AppState updateCustomProvider updates in place")
    func appStateUpdateCustomProvider() throws {
        let credentials = try OwnedProviderCredentialFixture()
        let defaults = TestDefaults(#function)
        defer { defaults.removeDomain() }
        let state = AppState(defaults: defaults, databaseBridge: credentials.bridge)
        state.saveProviderAPIKey(providerId: "c1", apiKey: "fixture-retained-key")
        let provider = CustomProvider(id: "c1", name: "Old Name", type: .openAI, baseURL: "https://old.test", isEnabled: false, models: [])
        state.customProviders = [provider]

        var updated = provider
        updated.name = "New Name"
        updated.baseURL = "https://new.test"
        state.updateCustomProvider(updated)

        #expect(state.customProviders[0].name == "New Name")
        #expect(state.customProviders[0].baseURL == "https://new.test")
        #expect(state.customProviders[0].apiKey == "fixture-retained-key")
        #expect(state.getProviderAPIKey(providerId: "c1") == "fixture-retained-key")
    }

    @Test("availableModels merges server and custom provider models")
    func appStateAvailableModels() {
        let state = AppState(defaults: TestDefaults(#function))
        state.serverProviders = [
            MimoProviderResponse(id: "srv1", name: "S1", models: ["a": MimoProviderModel(id: "a"), "b": MimoProviderModel(id: "b")])
        ]
        state.customProviders = [
            CustomProvider(id: "c1", name: "C1", type: .openAI, baseURL: "https://c.test", isEnabled: true, models: ["c", "d"])
        ]
        #expect(state.availableModels == ["a", "b", "c", "d"])
    }

    @Test("AppState openSettings shows settings panel")
    func appStateOpenSettings() {
        let state = AppState(defaults: TestDefaults(#function))
        state.showSettings = false
        state.openSettings()
        #expect(state.showSettings == true)
    }
}

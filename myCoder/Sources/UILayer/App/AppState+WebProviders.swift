import Foundation
import SwiftUI
import AppKit

/// Инъекция зависимостей обновления усилий: в приложении — реальный движок и
/// менеджер вкладок, в тестах — фейки. Поведение продакшена не меняется.
package struct WebEffortRefreshEnvironment {
    package var requireEngine: @MainActor () throws -> Void
    package var makeBridge: @MainActor (String) -> BrowserAutomationBridge

    package init(requireEngine: @escaping @MainActor () throws -> Void, makeBridge: @escaping @MainActor (String) -> BrowserAutomationBridge) {
        self.requireEngine = requireEngine
        self.makeBridge = makeBridge
    }

    package static let live = WebEffortRefreshEnvironment(
        requireEngine: { try EngineStatusCenter.shared.requireEngine() },
        makeBridge: { AntiBrowserTabManager.shared.bridge(tabKey: $0) }
    )
}

/// Веб-провайдеры: усилие и сессии чата.
extension AppState {
    package var selectedWebProviderConfig: WebProviderConfig? {
        guard let webID = WebProviderConnectivity.configID(fromOptionID: selectedProviderID) else { return nil }
        return WebProviderStore.load(defaults: defaults).first(where: { $0.id == webID })
    }

    package var availableWebEffortsForSelectedProvider: [WebEffort] {
        guard let config = selectedWebProviderConfig else { return [] }
        return WebProviderSelectionLogic.availableEfforts(
            for: config,
            modelID: effectiveSelectedModel()
        )
    }

    package var selectedWebEffort: WebEffort? {
        guard let config = selectedWebProviderConfig else { return nil }
        return WebSelectionReconciliationLogic.effortForModel(
            config: config,
            modelID: effectiveSelectedModel(),
            availableEfforts: availableWebEffortsForSelectedProvider
        )
    }

    /// - Input: id конфига, модель, effort.
    /// - Output: нет.
    /// - What: обновляет поля провайдера и сохраняет.
    /// - Dependencies: `WebProviderStore`, `defaults`.
    package func updateWebProvider(_ configID: String,
                                   modelID: String? = nil,
                                   effort: WebEffort? = nil) {
        var providers = WebProviderStore.load(defaults: defaults)
        guard let index = providers.firstIndex(where: { $0.id == configID }) else { return }
        if let modelID {
            providers[index] = WebProviderSelectionLogic.selectingModel(
                modelID,
                in: providers[index],
                availableModels: WebProviderConnectivity.models(for: providers[index])
            )
        }
        if let effort {
            providers[index] = WebProviderSelectionLogic.selectingEffort(effort, in: providers[index])
        }
        WebProviderStore.save(providers, defaults: defaults)
    }

    /// - Input: `effort`.
    /// - Output: нет.
    /// - What: обновляет effort у выбранного web-провайдера, если он доступен.
    /// - Dependencies: `WebProviderConnectivity`, `updateWebProvider`.
    package func selectWebEffort(_ effort: WebEffort) {
        guard let webID = WebProviderConnectivity.configID(fromOptionID: selectedProviderID),
              availableWebEffortsForSelectedProvider.contains(effort) else { return }
        updateWebProvider(webID, effort: effort)
        if let config = WebProviderStore.load(defaults: defaults).first(where: { $0.id == webID }) {
            Task { @MainActor in
                self.recordWebBrowserAction(action: "effort_selected",
                                            config: config,
                                            modelID: config.selectedModel,
                                            effort: effort,
                                            detail: "Composer effort selection")
            }
        }
        objectWillChange.send()
    }

    /// Применяет найденные уровни к конфигу. Вход: уровни и конфиг. Выход:
    /// копия конфига с выбранным первым уровнем (или `.medium`, если список
    /// пуст — защитный путь). Зависимостей нет.
    /// - Input: `efforts` — [WebEffort], `config` — WebProviderConfig
    /// - Output: WebProviderConfig
    /// - What: Применяет найденные уровни к конфигу. Вход: уровни и конфиг. Выход: копия конфига с выбранным первым уровнем (или `.medium`, если список пуст — защитный путь). Зависимостей нет.
    /// - Dependencies: `WebEffort`, `WebProviderConfig`
    package nonisolated static func webConfigApplyingEfforts(_ efforts: [WebEffort],
                                                     to config: WebProviderConfig) -> WebProviderConfig {
        var updated = config
        updated.effort = efforts.first ?? .medium
        updated.discoveredEffortLevels = efforts
        return updated
    }

    /// Сводка обновления усилий по уже профилированным моделям. Вход: конфиг.
    /// Выход: текст для панели. Зависимостей нет.
    /// - Input: `config` — WebProviderConfig
    /// - Output: String
    /// - What: Сводка обновления усилий по уже профилированным моделям. Вход: конфиг.
    /// - Dependencies: `WebProviderConfig`, `No`, `Per`
    package nonisolated static func webEffortRefreshSummary(for config: WebProviderConfig) -> String {
        let profiledCount = config.discoveredModels.filter { !$0.availableEfforts.isEmpty }.count
        return profiledCount == 0
            ? "No per-model effort controls were confirmed."
            : "Per-model effort detected for \(profiledCount) model(s)."
    }

    /// Refresh available effort/thinking levels for a web provider by reading
    /// the effort dropdown on the provider's web page.
    /// Returns a status message describing the result.
    @MainActor
    /// - Input: `config` — WebProviderConfig, `projectID` — String?, `chatID` — String?, `environment` — WebEffortRefreshEnvironment
    /// - Output: String
    /// - What: Refresh available effort/thinking levels for a web provider by reading the effort dropdown on the provider's web page. Returns a status message describing the result.
    /// - Dependencies: `WebProviderConfig`, `WebEffortRefreshEnvironment`, `WebProviderCatalog.loadBundled`, `AppLocalizationKey.locWebEffortNoSelector`, `BrowserAutomationBridge`, `AntiBrowserTabManager.makeKey`
    package func refreshWebEffort(for config: WebProviderConfig,
                          projectID: String? = nil,
                          chatID: String? = nil,
                          environment: WebEffortRefreshEnvironment = .live) async -> String {
        guard let effortSelector = try? WebProviderCatalog.loadBundled().selectors(for: config.vendor.id)?.effortDropdown else {
            return L.t(AppLocalizationKey.locWebEffortNoSelector)
        }
        let bridge: BrowserAutomationBridge
        do {
            try environment.requireEngine()
            let tabKey = AntiBrowserTabManager.makeKey(providerID: config.id,
                                                      projectID: projectID ?? "global",
                                                      chatID: chatID ?? "provider-default")
            bridge = environment.makeBridge(tabKey)
        } catch {
            return error.localizedDescription
        }
        return await refreshWebEffort(using: bridge,
                                      effortSelector: effortSelector,
                                      for: config)
    }

    /// Ядро обновления усилий с инъекцией моста: навигация, ожидание ввода,
    /// чтение уровней и сохранение конфига. Вход: мост, селектор усилий,
    /// конфиг. Выход: сообщение об успехе/ошибке. Зависимости: `WebModelDiscovery`
    /// и хранилище конфигов в `defaults` этого состояния.
    @MainActor
    /// - Input: `bridge` — BrowserAutomationBridge, `effortSelector` — String, `config` — WebProviderConfig
    /// - Output: String
    /// - What: Ядро обновления усилий с инъекцией моста: навигация, ожидание ввода, чтение уровней и сохранение конфига. Вход: мост, селектор усилий, конфиг. Выход: сообщение об успехе/ошибке. Зависимости: `WebModelDiscovery` и хранилище конфигов в `defaults` этого состояния.
    /// - Dependencies: `BrowserAutomationBridge`, `WebProviderConfig`, `WebVendorSelectors`, `AppLocalizationKey.locWebInputNotFound`, `WebModelDiscovery.discoverEffort`, `AppLocalizationKey.locWebEffortReadFailed`
    package func refreshWebEffort(using bridge: BrowserAutomationBridge,
                          effortSelector: String,
                          for config: WebProviderConfig) async -> String {
        let selectors = WebVendorSelectors(
            input: "textarea, div[contenteditable='true']",
            sendButton: "button[type='submit'], button[aria-label*='send'], button[data-testid='send-button']",
            responseContainer: "div[data-message-author-role='assistant'], div[class*='markdown'], div[class*='message']",
            stopButton: "button[aria-label*='stop'], button[data-testid='stop-button'], button[class*='stop']"
        )
        do {
            try await bridge.navigate(to: config.chatURL)
            var inputFound = false
            for _ in 0..<30 {
                if try await bridge.exists(selector: selectors.input) {
                    inputFound = true
                    break
                }
                await bridge.wait(ms: 500)
            }
            guard inputFound else {
                return L.t(AppLocalizationKey.locWebInputNotFound)
            }
            guard let efforts = await WebModelDiscovery.discoverEffort(using: bridge,
                                                                       effortDropdownSelector: effortSelector,
                                                                       vendor: config.vendor) else {
                return String(format: L.t(AppLocalizationKey.locWebEffortReadFailed), config.displayName)
            }
            let updated = Self.webConfigApplyingEfforts(efforts, to: config)
            WebProviderStore.save(
                WebProviderStore.upsert(updated,
                                        in: WebProviderStore.load(defaults: defaults)),
                defaults: defaults)
            if selectedProviderID == "web:\(config.id)" {
                selectProvider(selectedProviderID, persistPreference: false)
            }
            let count = efforts.count
            let plural = count == 1 ? "" : "s"
            let message = String(format: L.t(AppLocalizationKey.locWebLoadedEffort), count, plural, config.displayName)
            return message
        } catch {
            return String(format: L.t(AppLocalizationKey.locWebEffortRefreshFailed), error.localizedDescription)
        }
    }

    /// Refresh the complete model capability snapshot. `refreshWebModels` already
    /// probes effort and parameter controls for every validated model; calling
    /// the older provider-global effort probe afterwards would overwrite the
    /// atomic per-model result with an ambiguous union.
    @MainActor
    /// - Input: `config` — WebProviderConfig, `projectID` — String?, `chatID` — String?, `environment` — WebEffortRefreshEnvironment
    /// - Output: (modelsMsg: String, effortMsg: String)
    /// - What: Refresh the complete model capability snapshot. `refreshWebModels` already probes effort and parameter controls for every validated model; calling the older provider-global effort probe afterwards would overwrite the atomic per-model result with an ambiguous union.
    /// - Dependencies: `WebProviderConfig`, `WebEffortRefreshEnvironment`, `WebProviderStore.load`
    package func refreshWebModelsAndEffort(for config: WebProviderConfig,
                                   projectID: String? = nil,
                                   chatID: String? = nil,
                                   environment: WebEffortRefreshEnvironment = .live) async -> (modelsMsg: String, effortMsg: String) {
        let modelsMsg = await refreshWebModels(for: config, projectID: projectID, chatID: chatID, environment: environment)
        let refreshedConfig = WebProviderStore.load(defaults: defaults)
            .first(where: { $0.id == config.id }) ?? config
        return (modelsMsg, Self.webEffortRefreshSummary(for: refreshedConfig))
    }

    /// - Input: id провайдера.
    /// - Output: true, если сессия ещё не начиналась.
    /// - What: проверяет webSessionStarted.
    /// - Dependencies: `webSessionStarted`.
    package func webSessionIsFirstTurn(_ providerID: String) -> Bool { !webSessionStarted.contains(providerID) }

    /// - Input: id провайдера.
    /// - Output: нет.
    /// - What: помечает сессию начатой.
    /// - Dependencies: `webSessionStarted`.
    package func markWebSessionStarted(_ providerID: String) { webSessionStarted.insert(providerID) }

    /// - Input: id провайдера.
    /// - Output: нет.
    /// - What: снимает пометку.
    /// - Dependencies: `webSessionStarted`.
    package func resetWebSession(_ providerID: String) { webSessionStarted.remove(providerID) }

    /// - Input: ключ web-чата.
    /// - Output: true, если сессия ещё не начиналась.
    /// - What: проверяет отсутствие в webSessionStarted.
    /// - Dependencies: `webSessionStarted`.
    package func webSessionIsFirstTurn(_ key: WebRemoteChatKey) -> Bool { !webSessionStarted.contains(key.storageKey) }

    /// - Input: ключ.
    /// - Output: нет.
    /// - What: помечает сессию начатой.
    /// - Dependencies: `webSessionStarted`.
    package func markWebSessionStarted(_ key: WebRemoteChatKey) { webSessionStarted.insert(key.storageKey) }

    /// - Input: ключ.
    /// - Output: нет.
    /// - What: снимает пометку начала.
    /// - Dependencies: `webSessionStarted`.
    package func resetWebSession(_ key: WebRemoteChatKey) { webSessionStarted.remove(key.storageKey) }
}

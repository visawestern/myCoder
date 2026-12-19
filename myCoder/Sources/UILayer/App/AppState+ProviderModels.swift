import Foundation
import SwiftUI
import AppKit

/// Модели провайдеров: обновление списков, удаление, загрузка, сохранение.
extension AppState {
    /// - Input: id провайдера.
    /// - Output: нет.
    /// - What: находит провайдера и загружает его модели.
    /// - Dependencies: `loadModelsFromCustomProvider`.
    package func refreshModels(for providerID: String) {
        guard let provider = customProviders.first(where: { $0.id == providerID }) else { return }
        loadModelsFromCustomProvider(provider)
    }

    /// Background refresh of a local provider's model list (fetch → persist →
    /// reconcile selection). Never wipes: failed/empty fetch keeps everything
    /// as-is with an honest status message. `fetch` is injectable for tests.
    /// All state mutations hop to MainActor: @Published writes from a
    /// background task abort the app via AppKit menu assertions (crash
    /// 2026-10-15, `providerModelLoadMessages.modify` off-main).
    /// - Input: `providerID` — String, `fetch` — @escaping (LocalProviderConfig) async -> [String]?
    /// - Output: нет
    /// - What: Background refresh of a local provider's model list (fetch → persist → reconcile selection). Never wipes: failed/empty fetch keeps everything as-is with an honest status message. `fetch` is injectable for tests. All state mutations hop to MainActor: @Published writes from a background task abort the app via AppKit menu assertions (crash 2026-10-15, `providerModelLoadMessages.modify` off-main).
    /// - Dependencies: `LocalProviderConfig`, `LocalProviderLogic.fetchModels`
    package func refreshLocalModels(
        _ providerID: String,
        fetch: @escaping (LocalProviderConfig) async -> [String]? = { await LocalProviderLogic.fetchModels(for: $0) }
    ) async {
        guard !isRetiredProvider(providerID) else { return }
        let locals = LocalProviderLogic.load(defaults: defaults)
        guard let config = locals.first(where: { $0.id == providerID && $0.kind.supportsDirectAPI && $0.isEnabled }) else { return }
        let fresh = await fetch(config)
        await MainActor.run {
            guard !self.isRetiredProvider(providerID) else { return }
            guard let fresh, !fresh.isEmpty else {
                self.providerModelLoadMessages[providerID] =
                    "Could not refresh models from \(config.serveBaseURL). Check the server and credentials; keeping existing list."
                return
            }
            var updated = LocalProviderLogic.load(defaults: self.defaults)
            if let idx = updated.firstIndex(where: { $0.id == providerID }) {
                updated[idx].models = fresh
                LocalProviderLogic.save(updated, defaults: self.defaults)
            }
            if self.selectedProviderID == providerID {
                let next = LocalModelRefreshLogic.reconcile(current: self.selectedModel, fresh: fresh)
                if next != self.selectedModel {
                    self.selectedModel = next
                    self.defaults.set(next, forKey: "com.mycoder.selectedModel")
                }
            }
            self.providerModelLoadMessages[providerID] = "Loaded \(fresh.count) model\(fresh.count == 1 ? "" : "s") from \(config.serveBaseURL)."
        }
    }

    /// - Input: модель и провайдер.
    /// - Output: нет.
    /// - What: убирает модель и из models, и из customModels, и помечает скрытой.
    /// - Dependencies: `customProviders`.
    package func removeModel(_ modelID: String, from providerID: String) {
        guard !isRetiredProvider(providerID), let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
        customProviders[index].models.removeAll { $0 == modelID }
        customProviders[index].customModels.removeAll { $0 == modelID }
        if !customProviders[index].hiddenModels.contains(modelID) {
            customProviders[index].hiddenModels.append(modelID)
        }
        saveCustomProviders()
        if selectedProviderID == providerID && selectedModel == modelID {
            selectedModel = customProviders[index].models.first ?? ""
            defaults.set(selectedModel, forKey: "com.mycoder.selectedModel")
            defaults.set(selectedModel, forKey: "com.mycoder.preferredModelID")
            selectedVariant = ""
        }
        validateAndReconcileSelections()
    }

    /// - Input: id провайдера.
    /// - Output: сообщение о загрузке моделей или nil.
    /// - What: читает словарь сообщений.
    /// - Dependencies: `providerModelLoadMessages`.
    package func providerModelLoadMessage(for providerID: String) -> String? {
        providerModelLoadMessages[providerID]
    }

    /// - Input: провайдер и флаг проверки tool support.
    /// - Output: нет.
    /// - What: запрашивает модели у провайдера и обновляет каталог/сообщения.
    /// - Dependencies: `CustomProvider`, `providerModelLoadMessages`.
    package func loadModelsFromCustomProvider(_ provider: CustomProvider,
                                              probeToolSupport: Bool = false) {
        guard provider.type.supportsDirectAPI, !isRetiredProvider(provider.id) else { return }
        // Custom providers are stored locally and merged into the picker only.
        // MiMo Serve reads provider credentials from mimocode.json on disk; this
        // app does not push custom provider config to the server API.
        Task {
            // URL без схемы/хоста (например "not a url") URL(string:) всё равно
            // объект как относительный — раньше код уходил в сеть с 10с
            // таймаутом вместо мгновенного отказа. Единый валидатор отклоняет
            // такие адреса сразу (plan: ProviderEndpointLogic).
            guard let modelsURL = ProviderEndpointLogic.modelsURL(for: provider.baseURL),
                  let url = URL(string: modelsURL) else {
                await MainActor.run {
                    self.providerModelLoadMessages[provider.id] = "Invalid provider URL."
                }
                return
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            // Use UserDefaults-backed API key if available, fall back to plain storage
            let apiKey = provider.getSecureAPIKey() ?? ""
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode) else {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    await MainActor.run {
                        self.providerModelLoadMessages[provider.id] = "Model request failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)): \(String(body.prefix(180)))"
                    }
                    return
                }
                guard JSONValue.parsedIfJSON(data)?.objectValue != nil else {
                    await MainActor.run {
                        self.providerModelLoadMessages[provider.id] = "The provider returned an invalid model-list response."
                    }
                    return
                }
                // Direct APIs expose either data[].id or models[].name.
                // Keep refresh and Test Connection on one canonical parser so
                // blank IDs, fallback names, and duplicate rows behave alike.
                let discoveredModels = ProviderConnectionValidationLogic.modelIDs(from: data)
                let discoveredLimits = ModelOutputLimitLogic.outputLimits(fromModelsResponse: data)
                let models: [String] = discoveredModels
                guard !models.isEmpty else {
                    await MainActor.run {
                        self.providerModelLoadMessages[provider.id] = "No models were found in this provider's response. Check its API base URL."
                    }
                    return
                }
                let providerID = provider.id
                let loadedModels = models
                let modelCount = loadedModels.count
                let modelLoadMessage = "Loaded \(modelCount) model\(modelCount == 1 ? "" : "s")."
                await MainActor.run { [providerID, loadedModels, modelLoadMessage, discoveredLimits] in
                    guard !isRetiredProvider(providerID) else { return }
                    if let index = customProviders.firstIndex(where: { $0.id == providerID }) {
                        customProviders[index].models = CustomModelListLogic.mergedModels(
                            provider: customProviders[index],
                            discovered: loadedModels
                        )
                        customProviders[index].discoveredMaxOutputTokens.merge(discoveredLimits) { _, new in new }
                        saveCustomProviders()
                    }
                    providerModelLoadMessages[providerID] = modelLoadMessage
                    if selectedProviderID == providerID || selectedProviderID.isEmpty {
                        validateAndReconcileSelections()
                    }
                }
                // Поддержка нативных инструментов проверяется фактом, а не
                // галочкой: короткий запрос с list_dir при добавлении провайдера
                // (книга, п. 2.1). Неоднозначный ответ флаг не меняет.
                if probeToolSupport, !isRetiredProvider(providerID),
                   let support = await ProviderToolSupportProbe.probe(
                    baseURL: provider.baseURL, apiKey: apiKey, model: loadedModels[0]) {
                    await MainActor.run { [providerID, support] in
                        guard !isRetiredProvider(providerID), let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
                        customProviders[index].supportsTools = support
                        saveCustomProviders()
                        let verdict = support
                            ? "Native tools: supported."
                            : "Native tools: rejected by the provider, text emulation is used."
                        providerModelLoadMessages[providerID] =
                            (providerModelLoadMessages[providerID] ?? "") + " " + verdict
                    }
                }
            } catch {
                await MainActor.run {
                    self.providerModelLoadMessages[provider.id] = "Could not load models: \(error.localizedDescription)"
                }
            }
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: чистит apiKey и сохраняет список в defaults.
    /// - Dependencies: `customProviders`, `defaults`.
    package func saveCustomProviders() {
        // Strip apiKey fields before saving to UserDefaults — keys live in UserDefaults
        let cleanProviders = customProviders.map { provider -> CustomProvider in
            guard provider.type.supportsDirectAPI else { return provider }
            var clean = provider
            clean.apiKey = ""
            return clean
        }
        if let proposed = try? JSONEncoder().encode(cleanProviders),
           let data = ArchivedProviderRows.preserving(
               previous: defaults.data(forKey: "com.mycoder.customProviders"), proposed: proposed, typeKey: "type",
               active: { ProviderType(rawValue: $0)?.supportsDirectAPI == true }) {
            defaults.set(data, forKey: "com.mycoder.customProviders")
        }
        NotificationCenter.default.post(name: .providersChanged, object: nil)
    }
}

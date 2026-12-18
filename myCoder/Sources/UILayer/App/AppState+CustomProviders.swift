import Foundation
import SwiftUI
import AppKit

/// Свои провайдеры и их модели.
extension AppState {
    
    /// - Input: id провайдера и флаг.
    /// - Output: нет.
    /// - What: меняет isEnabled, сохраняет и при включении добавляет модели.
    /// - Dependencies: `saveCustomProviders`.
    package func setCustomProviderEnabled(_ providerID: String, isEnabled: Bool) {
        guard let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
        customProviders[index].isEnabled = isEnabled
        saveCustomProviders()
        if isEnabled {
            loadModelsFromCustomProvider(customProviders[index])
        }
        validateAndReconcileSelections()
    }

    /// - Input: провайдер.
    /// - Output: нет.
    /// - What: сохраняет API-ключ в keychain-мост, чистит plain-поле и добавляет провайдера.
    /// - Dependencies: `databaseBridge`, `customProviders`.
    package func addCustomProvider(_ provider: CustomProvider) {
        // Save API key to UserDefaults and clear plain storage before saving to UserDefaults
        if !provider.apiKey.isEmpty {
            databaseBridge.saveProviderAPIKey(providerId: provider.id, apiKey: provider.apiKey)
        }
        var cleanProvider = provider
        // In-memory copy keeps the working key (restored from UserDefaults) so
        // send-readiness validation sees the truth — the plain-key strip only
        // matters for the UserDefaults serialization below. Without this, a
        // freshly added/edited provider blocks sending with "requires an API
        // key" until the app restarts (audit ARCH-04).
        cleanProvider.apiKey = provider.apiKey.isEmpty
            ? (databaseBridge.getProviderAPIKey(providerId: provider.id) ?? "")
            : provider.apiKey
        if let index = customProviders.firstIndex(where: { $0.id == provider.id }) {
            customProviders[index] = cleanProvider
        } else {
            customProviders.append(cleanProvider)
        }
        saveCustomProviders()
        if provider.isEnabled {
            loadModelsFromCustomProvider(provider, probeToolSupport: true)
        }
    }

    /// - Input: провайдер.
    /// - Output: нет.
    /// - What: удаляет ключ, пул, enablement и самого провайдера, затем сохраняет.
    /// - Dependencies: `databaseBridge`, `ProviderAPIKeyPoolStore`, `ProviderEnablementStore`.
    package func removeCustomProvider(_ provider: CustomProvider) {
        databaseBridge.deleteProviderAPIKey(providerId: provider.id)
        ProviderAPIKeyPoolStore.remove(providerID: provider.id, defaults: defaults)
        ProviderEnablementStore.clear(providerID: provider.id, defaults: defaults)
        customProviders.removeAll { $0.id == provider.id }
        saveCustomProviders()
        validateAndReconcileSelections()
    }

    /// - Input: обновлённый провайдер.
    /// - Output: нет.
    /// - What: сохраняет ключ и заменяет запись по id.
    /// - Dependencies: `databaseBridge`.
    package func updateCustomProvider(_ updated: CustomProvider) {
        guard let index = customProviders.firstIndex(where: { $0.id == updated.id }) else { return }
        // Save API key to UserDefaults and clear plain storage
        if !updated.apiKey.isEmpty {
            databaseBridge.saveProviderAPIKey(providerId: updated.id, apiKey: updated.apiKey)
        }
        var cleanProvider = updated
        // Same ARCH-04 fix as addCustomProvider: the in-memory copy must
        // reflect the UserDefaults-resident key so readiness checks pass and the
        // OpenAI-compatible send route can resolve it without a restart.
        cleanProvider.apiKey = updated.apiKey.isEmpty
            ? (databaseBridge.getProviderAPIKey(providerId: updated.id) ?? "")
            : updated.apiKey
        customProviders[index] = cleanProvider
        saveCustomProviders()
        validateAndReconcileSelections()
    }

    /// Rename a custom provider's model in place. The new id becomes a manual
    /// entry and the old one is hidden, so a catalog refresh merges cleanly
    /// instead of reverting the rename to the server-side list.
    /// - Input: `providerID` — String, `modelID` — String, `newName` — String
    /// - Output: нет
    /// - What: Rename a custom provider's model in place. The new id becomes a manual entry and the old one is hidden, so a catalog refresh merges cleanly instead of reverting the rename to the server-side list.
    /// - Dependencies: нет
    package func renameCustomModel(providerID: String, modelID: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != modelID else { return }
        guard let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
        var provider = customProviders[index]
        provider.customModels.removeAll { $0 == modelID }
        if !provider.hiddenModels.contains(modelID) {
            provider.hiddenModels.append(modelID)
        }
        if !provider.customModels.contains(trimmed) {
            provider.customModels.append(trimmed)
        }
        provider.models = provider.models.map { $0 == modelID ? trimmed : $0 }
        if !provider.models.contains(trimmed) {
            provider.models.append(trimmed)
        }
        customProviders[index] = provider
        saveCustomProviders()
        if selectedProviderID == providerID && selectedModel == modelID {
            selectedModel = trimmed
            defaults.set(trimmed, forKey: "com.mycoder.selectedModel")
            defaults.set(trimmed, forKey: "com.mycoder.preferredModelID")
        }
        validateAndReconcileSelections()
    }

    /// Clone a model entry under a new id (manual entry, survives refresh).
    /// - Input: `providerID` — String, `modelID` — String, `newName` — String
    /// - Output: нет
    /// - What: Clone a model entry under a new id (manual entry, survives refresh).
    /// - Dependencies: нет
    package func cloneCustomModel(providerID: String, modelID: String, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != modelID else { return }
        guard let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
        var provider = customProviders[index]
        guard !provider.models.contains(trimmed) else { return }
        provider.customModels.append(trimmed)
        provider.hiddenModels.removeAll { $0 == trimmed }
        provider.models.append(trimmed)
        customProviders[index] = provider
        saveCustomProviders()
        validateAndReconcileSelections()
    }

    /// Add a fully custom model id that the provider's catalog may not list.
    /// - Input: `providerID` — String, `modelID` — String
    /// - Output: нет
    /// - What: Add a fully custom model id that the provider's catalog may not list.
    /// - Dependencies: нет
    package func addCustomModel(providerID: String, modelID: String) {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
        var provider = customProviders[index]
        guard !provider.models.contains(trimmed) else { return }
        provider.customModels.append(trimmed)
        provider.hiddenModels.removeAll { $0 == trimmed }
        provider.models.append(trimmed)
        customProviders[index] = provider
        saveCustomProviders()
        validateAndReconcileSelections()
    }

    /// - Input: URL, ключ, тип.
    /// - Output: true, если /models ответил успешно.
    /// - What: GET-запрос с таймаутом и проверкой ответа.
    /// - Dependencies: `ProviderEndpointLogic.modelsURL`, `URLSession`.
    package func testProvider(url: String, apiKey: String, type: ProviderType) async -> Bool {
        guard let modelsURLString = ProviderEndpointLogic.modelsURL(for: url),
              let testURL = URL(string: modelsURLString) else { return false }
        var request = URLRequest(url: testURL)
        request.timeoutInterval = 10
        
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return ProviderConnectionValidationLogic.isValidModelsResponse(statusCode: http.statusCode, body: data)
        } catch {
            return false
        }
    }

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
        let locals = LocalProviderLogic.load(defaults: defaults)
        guard let config = locals.first(where: { $0.id == providerID && $0.isEnabled }) else { return }
        let fresh = await fetch(config)
        await MainActor.run {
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
        guard let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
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
                guard (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) != nil else {
                    await MainActor.run {
                        self.providerModelLoadMessages[provider.id] = "The provider returned an invalid model-list response."
                    }
                    return
                }
                // OpenAI-compatible: { data: [{ id }] }; Ollama: { models:
                // [{ name }] }; Google: { models: [{ name: "models/..." }] }.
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
                if probeToolSupport,
                   let support = await ProviderToolSupportProbe.probe(
                    baseURL: provider.baseURL, apiKey: apiKey, model: loadedModels[0]) {
                    await MainActor.run { [providerID, support] in
                        guard let index = customProviders.firstIndex(where: { $0.id == providerID }) else { return }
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
            var clean = provider
            clean.apiKey = ""
            return clean
        }
        if let data = try? JSONEncoder().encode(cleanProviders) {
            defaults.set(data, forKey: "com.mycoder.customProviders")
        }
        NotificationCenter.default.post(name: .providersChanged, object: nil)
    }
}

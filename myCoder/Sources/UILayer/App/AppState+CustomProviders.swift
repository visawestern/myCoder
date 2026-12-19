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
        guard let index = customProviders.firstIndex(where: { $0.id == providerID && $0.type.supportsDirectAPI }) else { return }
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
        guard provider.type.supportsDirectAPI, !isRetiredProvider(provider.id) else { return }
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
        guard !isRetiredProvider(provider.id) else { return }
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
        guard updated.type.supportsDirectAPI, !isRetiredProvider(updated.id), let index = customProviders.firstIndex(where: { $0.id == updated.id }) else { return }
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
        guard let index = customProviders.firstIndex(where: { $0.id == providerID && $0.type.supportsDirectAPI }) else { return }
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
        guard let index = customProviders.firstIndex(where: { $0.id == providerID && $0.type.supportsDirectAPI }) else { return }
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
        guard let index = customProviders.firstIndex(where: { $0.id == providerID && $0.type.supportsDirectAPI }) else { return }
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
        guard type.supportsDirectAPI, let modelsURLString = ProviderEndpointLogic.modelsURL(for: url),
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

}

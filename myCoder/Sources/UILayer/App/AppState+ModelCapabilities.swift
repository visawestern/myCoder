import Foundation
import SwiftUI
import AppKit

/// Возможности выбранной модели и провайдера, синхронизация уровня доступа.
extension AppState {
    package var availableVariantsForSelectedModel: [String] {
        ProviderSettingsLogic.availableVariants(
            for: selectedModel,
            in: serverProviders,
            providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
            customProviders: customProviders
        )
    }

    package var supportsReasoningForSelectedModel: Bool {
        ProviderSettingsLogic.supportsReasoning(
            for: selectedModel,
            in: serverProviders,
            providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
            customProviders: customProviders
        )
    }

    /// Whether the currently selected provider is an ACP-enabled custom provider.
    package var isSelectedACPProvider: Bool {
        guard !isRetiredProvider(selectedProviderID), let custom = customProviders.first(where: { $0.id == selectedProviderID }) else {
            return false
        }
        return custom.type == .acp && custom.acpEnabled
    }

    /// Whether the currently selected provider is a browser web provider.
    /// Used to hide non-web controls (variant/effort menus) from the
    /// composer — web effort is discovered with each model and injected
    /// by the driver, never hand-picked (user directive 2026-09-06).
    package var isSelectedWebProvider: Bool {
        WebProviderConnectivity.configID(fromOptionID: selectedProviderID) != nil
    }

    /// Returns an `ACPClient` for the currently selected ACP provider, or nil.
    package var acpClient: ACPClient? {
        guard isSelectedACPProvider,
              let custom = customProviders.first(where: { $0.id == selectedProviderID }),
              let url = URL(string: custom.baseURL) else {
            return nil
        }
        let key = custom.apiKey
        return ACPClient(baseURL: url, apiKey: key)
    }

    /// Применяет к состоянию выбор режима, провайдера, модели и варианта из запроса отправки.
    ///
    /// - Input: selections — выбор сессии (agentMode, providerID, modelID, variant); любое поле может быть nil.
    /// - Output: нет — меняет agentMode, провайдера, модель и вариант.
    /// - What: Пустые и nil поля пропускаются. Провайдер выбирается только если он есть в providerOptions. Модель применяется, если она есть у провайдера или провайдер существует в списке. Вариант нормализуется под модель. Если режим plan не поддерживается моделью — откат на build.
    /// - Dependencies: selectProvider, selectModel, ProviderSettingsLogic, ProviderCapabilityGates
    package func applySendSelections(_ selections: SessionSendSelections) {
        // A restored remote conversation retains its own archived provider/model.
        // Do not silently apply model settings or permissions to another provider.
        if let provider = selections.providerID, isRetiredProvider(provider) {
            selectedProviderID = provider
            if let model = selections.modelID { selectedModel = model }
            selectedVariant = ""
            return
        }
        if let agentMode = selections.agentMode {
            self.agentMode = agentMode
        }
        if let providerID = selections.providerID, !providerID.isEmpty {
            if providerOptions.contains(where: { $0.id == providerID }) {
                selectProvider(providerID)
            }
        }
        if let modelID = selections.modelID, !modelID.isEmpty {
            if modelsForSelectedProvider.contains(modelID) {
                selectModel(modelID)
            } else if providerOptions.contains(where: { $0.id == selections.providerID ?? selectedProviderID }) {
                selectModel(modelID)
            }
        }
        if let variant = selections.variant, !variant.isEmpty {
            selectedVariant = ProviderSettingsLogic.normalizedVariant(
                variant,
                for: selectedModel,
                in: serverProviders,
                providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
                customProviders: customProviders
            ) ?? variant
        }
        if agentMode == .plan,
           !ProviderCapabilityGates.canSelectPlanAgent(
               modelID: selectedModel,
               providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
               providers: serverProviders,
               customProviders: customProviders
           ) {
            agentMode = .build
        }
    }

    /// Отправляет уровень доступа приложения на сервер как патч permission.
    ///
    /// - Input: нет
    /// - Output: нет — ошибки только логируются.
    /// - What: Без подключения к серверу выходит. Иначе формирует патч через AccessLevelPermissionLogic и вызывает updateGlobalConfig.
    /// - Dependencies: mimoClient, AccessLevelPermissionLogic, serverConnected
    package func applyAccessLevelToServer() async {
        guard serverConnected else { return }
        let patch: JSONValue = [
            "permission": .object(AccessLevelPermissionLogic.permissionPatch(for: accessLevel).mapValues(JSONValue.string))
        ]
        do {
            _ = try await mimoClient.updateGlobalConfig(patch)
        } catch {
           AppLog.append("Failed to update permission config: \(error)")
        }
    }

    /// Читает уровень доступа из глобального конфига сервера и применяет локально.
    ///
    /// - Input: нет
    /// - Output: нет — обновляет accessLevel; ошибки только логируются.
    /// - What: applies the existing local mapping only for the connection visit that requested it.
    /// - Dependencies: mimoClient, AccessLevelPermissionLogic, isSyncingAccessLevel
    package func syncAccessLevelFromServer() async {
        let client = mimoClient
        let ownerDefaults = defaults
        let wasReady = serverConnected && Self.serverConnectionEnabled(defaults: ownerDefaults)
        let readID = UUID()
        server.accessConfigReadID = readID
        defer {
            if server.accessConfigReadID == readID { server.accessConfigReadID = nil }
        }
        let ownsRead = {
            wasReady && self.server.accessConfigReadID == readID && self.mimoClient === client
                && self.defaults === ownerDefaults && self.serverConnected && !Task.isCancelled
                && Self.serverConnectionEnabled(defaults: ownerDefaults)
        }
        do {
            let config = try await client.globalConfig()
            guard ownsRead() else { return }
            let mapped = AccessLevelPermissionLogic.accessLevel(from: config.permission?.asDictionary)
            isSyncingAccessLevel = true
            defer { isSyncingAccessLevel = false }
            accessLevel = mapped
        } catch {
            guard ownsRead() else { return }
            AppLog.append("Failed to sync access level: \(error)")
        }
    }
}

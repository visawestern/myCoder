import Foundation
import SwiftUI
import AppKit

/// Выбор модели и провайдера.
extension AppState {
    package var availableModels: [String] {
        ProviderSettingsLogic.mergeModelIDs(
            serverProviders: serverProviders,
            customProviders: customProviders,
            isDisabled: { [defaults] providerID, modelID in
                DisabledModelStore.isDisabled(
                    providerID: providerID,
                    modelID: modelID,
                    defaults: defaults
                )
            }
        )
    }

    /// - Input: the selected session model.
    /// - Output: its stored identifier.
    /// - What: reads the current model without resolving retired vendor settings.
    /// - Dependencies: selectedModel.
    package func effectiveSelectedModel() -> String {
        return selectedModel
    }

    package var modelsForSelectedProvider: [String] {
        guard !isRetiredProvider(selectedProviderID) else { return [] }
        // Local provider selected → its loaded models.
        if let local = LocalProviderLogic.load(defaults: defaults).first(where: { $0.id == selectedProviderID && $0.kind.supportsDirectAPI }) {
            let disabled = DisabledModelStore.disabledModels(for: local.id, defaults: defaults)
            return local.models.filter { !disabled.contains($0) }
        }
        let disabled = DisabledModelStore.disabledModels(for: selectedProviderID, defaults: defaults)
        return ProviderSettingsLogic.models(
            for: selectedProviderID,
            in: serverProviders,
            customProviders: customProviders
        ).filter { !disabled.contains($0) }
    }

    package var supportsToolcallForSelection: Bool {
        ProviderCapabilityGates.canUseTools(
            modelID: effectiveSelectedModel(),
            providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
            providers: serverProviders,
            customProviders: customProviders
        )
    }

    /// The provider the user explicitly picked; survives fallbacks while the
    /// provider is offline and is restored once it reappears.
    package var preferredProviderID: String {
        defaults.string(forKey: "com.mycoder.preferredProviderID")
            ?? defaults.string(forKey: "com.mycoder.selectedProviderID")
            ?? ""
    }

    package var preferredModelID: String {
        defaults.string(forKey: "com.mycoder.preferredModelID")
            ?? defaults.string(forKey: "com.mycoder.selectedModel")
            ?? ""
    }

    /// Выбирает модель текущего провайдера и сохраняет выбор.
    ///
    /// - Input: modelID — id модели (пустая строка сбрасывает выбор); persistPreference — записывать ли выбор как предпочтение пользователя (false для временных откатов).
    /// - Output: нет — обновляет selectedModel, selectedVariant, UserDefaults и модель открытого чата.
    /// - What: Архивный провайдер остаётся без изменений. Для активного провайдера проверяет доступность модели, нормализует вариант и сохраняет выбор в открытый чат.
    /// - Dependencies: UserDefaults, ProviderSettingsLogic, persistSelectionToSelectedSession
    package func selectModel(_ modelID: String, persistPreference: Bool = true, persistToSession: Bool = true) {
        guard !isRetiredProvider(selectedProviderID) else { return }
        defer { if persistToSession { persistSelectionToSelectedSession() } }
        if modelID.isEmpty {
            selectedModel = ""
            defaults.set("", forKey: "com.mycoder.selectedModel")
            if persistPreference {
                defaults.set("", forKey: "com.mycoder.preferredModelID")
            }
            return
        }
        guard modelsForSelectedProvider.contains(modelID) else { return }
        selectedModel = modelID
        defaults.set(modelID, forKey: "com.mycoder.selectedModel")
        if persistPreference {
            defaults.set(modelID, forKey: "com.mycoder.preferredModelID")
        }
        selectedVariant = ProviderSettingsLogic.normalizedVariant(
            selectedVariant.isEmpty ? nil : selectedVariant,
            for: modelID,
            in: serverProviders,
            providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
            customProviders: customProviders
        ) ?? ""
    }

    /// Store the current provider/model on the open chat so reopening it
    /// restores the same selection.
    /// - Input: нет
    /// - Output: нет
    /// - What: Store the current provider/model on the open chat so reopening it restores the same selection.
    /// - Dependencies: нет
    package func persistSelectionToSelectedSession() {
        guard let sessionID = sessionRecords.selectedID else { return }
        let modelID = selectedModel
        let providerID = selectedProviderID
        databaseBridge.setSessionModel(
            sessionId: sessionID,
            modelID: modelID,
            providerID: providerID
        )
        // A nested model choice can run when the row publishes. Do not save
        // the outer revision again after publishing it.
        updateSessionRecord(id: sessionID) {
            $0.modelID = modelID
            $0.providerID = providerID
        }
    }

    /// Restore the provider/model a chat used last. Chats without their own
    /// selection fall back to the last selection made outside any chat.
    /// - Input: `session` — ChatSession
    /// - Output: нет
    /// - What: Restore the provider/model a chat used last. Chats without their own selection fall back to the last selection made outside any chat.
    /// - Dependencies: `ChatSession`, `SessionModelSelectionLogic.resolve`, `SessionModelSelectionLogic.modelToRestore`
    package func restoreSelection(for session: ChatSession) {
        let selection = SessionModelSelectionLogic.resolve(
            sessionProviderID: session.providerID,
            sessionModelID: session.modelID,
            preferredProviderID: defaults.string(forKey: "com.mycoder.preferredProviderID"),
            preferredModelID: defaults.string(forKey: "com.mycoder.preferredModelID")
        )
        guard !selection.providerID.isEmpty else { return }
        if isRetiredProvider(selection.providerID) {
            // Read-only history: no selectProvider call, probe, fallback or persistence.
            selectedProviderID = selection.providerID
            selectedModel = selection.modelID
            selectedVariant = ""
            return
        }
        if selection.providerID != selectedProviderID {
            selectProvider(selection.providerID, persistPreference: false)
        }
        let available = modelsForSelectedProvider
        guard let modelID = SessionModelSelectionLogic.modelToRestore(
            selection.modelID,
            availableModels: available
        ) else { return }
        guard modelID != selectedModel else { return }
        if available.isEmpty {
            // Список моделей ещё не загружен: `selectModel` отверг бы модель,
            // а откат провайдера уже записал в чат пустую — возвращаем модель
            // чата и сохраняем её обратно (без смены глобального предпочтения).
            selectedModel = modelID
            persistSelectionToSelectedSession()
        } else {
            selectModel(modelID, persistPreference: false)
        }
    }

    /// Сверяет выбранные провайдер/модель с доступными и чинит несогласованность.
    ///
    /// - Input: нет
    /// - Output: нет — может сменить провайдера, модель и вариант.
    /// - What: Приводит провайдера к каноническому id, при отсутствии опций выбирает первый включённый серверный провайдер. Восстанавливает явное предпочтение пользователя, как только оно снова доступно; иначе временно берёт первый доступный (не затирая предпочтение). Затем восстанавливает предпочтительную модель и каскадом ProviderSelectionLogic подбирает модель и вариант.
    /// - Dependencies: ProviderDuplicationLogic, SelectionRestoreLogic, ProviderSelectionLogic, ProviderEnablementStore, UserDefaults
    package func validateAndReconcileSelections() {
        guard !isRetiredProvider(selectedProviderID) else { return }
        let rawOptions = rawProviderOptions(includeDisabled: false)
        let canonicalID = ProviderDuplicationLogic.canonicalID(
            for: selectedProviderID,
            in: rawOptions
        )
        if canonicalID != selectedProviderID {
            selectProvider(canonicalID, persistPreference: false)
        }

        let options = ProviderDuplicationLogic.deduplicatedOptions(rawOptions)
        if options.isEmpty {
            // Only an enabled server row may be picked as a fallback — a row
            // the user switched off must never become the active provider.
            if selectedProviderID.isEmpty,
               let firstServer = serverProviders.first(where: {
                   !ProviderEnablementStore.isDisabled($0.id, defaults: defaults)
               }) {
                selectProvider(firstServer.id, persistPreference: false)
            }
            return
        }

        // Restore the user's explicit choice as soon as it is available again.
        if let restored = SelectionRestoreLogic.resolvedProviderID(
            preferred: preferredProviderID,
            current: selectedProviderID,
            options: options.map(\.id)
        ) {
            selectProvider(restored, persistPreference: false)
            restorePreferredModelIfAvailable()
            return
        }

        if selectedProviderID.isEmpty || !options.contains(where: { $0.id == selectedProviderID }) {
            // Temporary fallback — must not overwrite the stored preference.
            selectProvider(options[0].id, persistPreference: false)
            return
        }

        restorePreferredModelIfAvailable()

        let result = ProviderSelectionLogic.cascade(
            to: selectedProviderID,
            currentModelID: selectedModel,
            currentVariant: selectedVariant.isEmpty ? nil : selectedVariant,
            serverProviders: serverProviders,
            customProviders: customProviders
        )
        selectedModel = result.modelID
        defaults.set(result.modelID, forKey: "com.mycoder.selectedModel")
        selectedVariant = result.variant ?? ""
    }

    /// Возвращает предпочтительную модель, если она доступна у выбранного провайдера.
    ///
    /// - Input: нет
    /// - Output: нет — может сменить selectedModel.
    /// - What: Восстанавливает доступную модель активного провайдера без изменения предпочтения.
    /// - Dependencies: SelectionRestoreLogic, selectModel
    private func restorePreferredModelIfAvailable() {
        if let restoredModel = SelectionRestoreLogic.resolvedModelID(
            preferred: preferredModelID,
            current: selectedModel,
            options: modelsForSelectedProvider
        ) {
            selectModel(restoredModel, persistPreference: false)
        }
    }

}

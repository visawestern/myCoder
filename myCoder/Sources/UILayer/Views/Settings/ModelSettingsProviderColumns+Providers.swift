import SwiftUI

extension ModelSettingsProviderColumns {
    package var options: [ProviderOption] {
        appState.manageableProviderOptions
    }

    /// - Input: id опции провайдера.
    /// - Output: web-конфиг или nil.
    /// - What: достаёт configID и ищет конфиг в store.
    /// - Dependencies: `WebProviderConnectivity.configID`, `WebProviderStore.load`.
    package func webConfig(for providerID: String) -> WebProviderConfig? {
        guard let id = WebProviderConnectivity.configID(fromOptionID: providerID) else { return nil }
        return WebProviderStore.load().first(where: { $0.id == id })
    }

    /// - Input: `option`.
    /// - Output: true для кастомного, локального или web-провайдера.
    /// - What: объединяет три источника.
    /// - Dependencies: `localProvider`, `webConfig`.
    package func isMutableProvider(_ option: ProviderOption) -> Bool {
        option.isCustom || localProvider(for: option.id) != nil || webConfig(for: option.id) != nil
    }

    /// - Input: id провайдера.
    /// - Output: локальный конфиг или nil.
    /// - What: ищет в загруженных локальных провайдерах.
    /// - Dependencies: `LocalProviderLogic.load`.
    package func localProvider(for providerID: String) -> LocalProviderConfig? {
        LocalProviderLogic.load().first(where: { $0.id == providerID })
    }

    /// - Input: id провайдера.
    /// - Output: кастомный провайдер или nil.
    /// - What: ищет в `appState.customProviders`.
    /// - Dependencies: `appState`.
    package func customProvider(for providerID: String) -> CustomProvider? {
        appState.customProviders.first(where: { $0.id == providerID })
    }

    /// - Input: `option`.
    /// - Output: включён ли провайдер.
    /// - What: делегирует `appState`.
    /// - Dependencies: `appState.isProviderEnabled`.
    package func isProviderEnabled(_ option: ProviderOption) -> Bool {
        appState.isProviderEnabled(option.id)
    }

    /// - Input: `option`, `enabled`.
    /// - Output: нет.
    /// - What: делегирует `appState`.
    /// - Dependencies: `appState.setProviderEnabled`.
    package func setProviderEnabled(_ option: ProviderOption, enabled: Bool) {
        appState.setProviderEnabled(option.id, isEnabled: enabled)
    }

    /// - Input: `option`.
    /// - Output: true, если провайдер можно переименовать.
    /// - What: совпадает с isMutableProvider.
    /// - Dependencies: `isMutableProvider`.
    package func isRenameableProvider(_ option: ProviderOption) -> Bool {
        isMutableProvider(option)
    }

    /// - Input: `option`.
    /// - Output: нет.
    /// - What: сохраняет trimmed-имя или откатывает черновик к исходному.
    /// - Dependencies: `providerNameDraft`, `appState`.
    package func commitProviderName(_ option: ProviderOption) {
        let trimmed = providerNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            providerNameDraft = option.name
            return
        }
        guard trimmed != option.name else { return }
        if let index = appState.customProviders.firstIndex(where: { $0.id == option.id }) {
            var updated = appState.customProviders[index]
            updated.name = trimmed
            appState.updateCustomProvider(updated)
            return
        }
        if var local = localProvider(for: option.id) {
            local.name = trimmed
            LocalProviderLogic.update(local)
            return
        }
        if let web = webConfig(for: option.id) {
            var configs = WebProviderStore.load()
            guard let index = configs.firstIndex(where: { $0.id == web.id }) else { return }
            configs[index].displayName = trimmed
            WebProviderStore.save(configs)
        }
    }

    /// - Input: `providerID`.
    /// - Output: нет.
    /// - What: применяет черновики URL/имени к кастомному провайдеру.
    /// - Dependencies: `appState.customProviders`, `customBaseURLDraft`.
    package func commitCustomProviderDraft(_ providerID: String) {
        guard let index = appState.customProviders.firstIndex(where: { $0.id == providerID }) else { return }
        var updated = appState.customProviders[index]
        let url = customBaseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestLimit = Int(customRequestLimitDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let tokenQuota = Int(customTokenQuotaDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let perKeyLimit = Int(customPerKeyLimitDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let defaultMaxTokens = Int(customDefaultMaxTokensDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let poolSplit = ProviderAPIKeyListLogic.split(list: apiKeysPoolRows)
        // Единый источник основного ключа — первая строка пула; отдельного
        // поля «API-ключ» нет (директива 2026-11-14).
        let key = poolSplit.primary
        let poolChanged = poolSplit.pool != ProviderAPIKeyPoolStore.load(providerID: providerID)
            || poolSplit.primary != key
        let fieldsChanged = url != updated.baseURL
            || key != (updated.getSecureAPIKey() ?? "")
            || requestLimit != updated.requestLimitPerMinute
            || tokenQuota != updated.tokenQuotaPerMinute
            || perKeyLimit != updated.apiKeyLimitPerMinute
            || defaultMaxTokens != updated.defaultMaxTokens
        guard fieldsChanged || poolChanged else { return }
        updated.baseURL = url
        updated.apiKey = poolSplit.primary
        updated.requestLimitPerMinute = max(0, requestLimit)
        updated.tokenQuotaPerMinute = max(0, tokenQuota)
        updated.apiKeyLimitPerMinute = max(0, perKeyLimit)
        updated.defaultMaxTokens = max(0, defaultMaxTokens)
        appState.updateCustomProvider(updated)
        if poolChanged {
            ProviderAPIKeyPoolStore.save(providerID: providerID, pool: poolSplit.pool)
        }
    }

    /// - Input: `providerID`.
    /// - Output: нет.
    /// - What: применяет черновики host/port к локальному провайдеру.
    /// - Dependencies: `localProvider`, `localHostDraft`, `localPortDraft`.
    package func commitLocalProviderDraft(_ providerID: String) {
        guard var local = localProvider(for: providerID) else { return }
        let host = localHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(localPortDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? local.port
        guard !host.isEmpty, host != local.host || port != local.port else { return }
        local.host = host
        local.port = port
        LocalProviderLogic.update(local)
    }

    /// - Input: `option`.
    /// - Output: нет.
    /// - What: обновляет модели кастомного, локального или web-провайдера.
    /// - Dependencies: `customProvider`, `localProvider`, `webConfig`.
    package func refreshProvider(_ option: ProviderOption) {
        localRefreshMessage = nil
        if let custom = customProvider(for: option.id) {
            appState.refreshModels(for: custom.id)
            return
        }
        if let local = localProvider(for: option.id) {
            Task {
                await appState.refreshLocalModels(local.id)
                await MainActor.run {
                    let refreshed = localProvider(for: option.id)
                    localRefreshMessage = refreshed.map {
                        L.t(AppLocalizationKey.locModelsCount, $0.models.count)
                    }
                }
            }
            return
        }
        if let web = webConfig(for: option.id) {
            Task {
                let message = await appState.refreshWebModels(for: web)
                await MainActor.run { localRefreshMessage = message }
            }
        }
    }

    /// - Input: `option`.
    /// - Output: нет.
    /// - What: запоминает деталь и выбирает провайдера в appState, если он включён.
    /// - Dependencies: `detailProviderID`, `appState.selectProvider`.
    package func selectProvider(_ option: ProviderOption) {
        detailProviderID = option.id
        guard isProviderEnabled(option) else { return }
        appState.selectProvider(option.id)
    }

    /// - Input: `option`.
    /// - Output: нет.
    /// - What: удаляет кастомного провайдера и чистит его отключённые модели.
    /// - Dependencies: `appState.removeCustomProvider`, `DisabledModelStore.clear`.
    package func removeProvider(_ option: ProviderOption) {
        if let custom = customProvider(for: option.id) {
            appState.removeCustomProvider(custom)
            DisabledModelStore.clear(providerID: custom.id)
            return
        }
        if let local = localProvider(for: option.id) {
            LocalProviderLogic.remove(id: local.id)
            DisabledModelStore.clear(providerID: local.id)
            if appState.selectedProviderID == option.id { appState.selectProvider("") }
            return
        }
        if let web = webConfig(for: option.id) {
            var configs = WebProviderStore.load()
            configs.removeAll { $0.id == web.id }
            WebProviderStore.save(configs)
            if appState.selectedProviderID == option.id { appState.selectProvider("") }
        }
    }

    /// - Input: id провайдера.
    /// - Output: true для кастомного или локального.
    /// - What: проверяет наличие владельца моделей.
    /// - Dependencies: `customProvider`, `localProvider`.
    package func canDeleteModels(providerID: String) -> Bool {
        customProvider(for: providerID) != nil || localProvider(for: providerID) != nil
    }

    /// - Input: модель и провайдер.
    /// - Output: нет.
    /// - What: удаляет модель у кастомного провайдера или скрывает у остальных.
    /// - Dependencies: `appState.removeModel`, `customProvider`.
    package func deleteModel(_ modelID: String, from providerID: String) {
        if customProvider(for: providerID) != nil {
            appState.removeModel(modelID, from: providerID)
            return
        }
        guard localProvider(for: providerID) != nil else { return }
        LocalProviderLogic.removeModel(modelID, from: providerID)
    }

    /// - Input: модель и провайдер.
    /// - Output: true, если модель выключена.
    /// - What: инверсия `appState.isModelEnabled`.
    /// - Dependencies: `appState`.
    package func isModelDisabled(_ modelID: String, providerID: String) -> Bool {
        !appState.isModelEnabled(providerID: providerID, modelID: modelID)
    }

    /// Delegates to the single mutation path in `AppState`: the store is
    /// updated, the catalog revision is published and the selection is kept
    /// valid. The row itself holds no copy of the flag.
    /// - Input: `modelID` — String, `providerID` — String, `enabled` — Bool?
    /// - Output: нет
    /// - What: Delegates to the single mutation path in `AppState`: the store is updated, the catalog revision is published and the selection is kept valid. The row itself holds no copy of the flag.
    /// - Dependencies: нет
    package func toggleModelDisabled(_ modelID: String, providerID: String, enabled: Bool? = nil) {
        // Without an explicit value the switch flips: a disabled row becomes
        // enabled. Both the row toggle and the menu use this one path.
        let newValue = enabled ?? isModelDisabled(modelID, providerID: providerID)
        appState.setModelEnabled(
            providerID: providerID,
            modelID: modelID,
            isEnabled: newValue
        )
    }

    /// - Input: модель и провайдер.
    /// - Output: true, если именно они в режиме переименования.
    /// - What: сравнивает два поля состояния.
    /// - Dependencies: `editingModelProviderID`, `editingModelID`.
    package func isEditingModel(modelID: String, providerID: String) -> Bool {
        editingModelProviderID == providerID && editingModelID == modelID
    }

    /// - Input: модель и провайдер.
    /// - Output: нет.
    /// - What: включает режим переименования с черновиком = modelID.
    /// - Dependencies: `editingModelProviderID`, `editingModelID`, `editingModelDraft`.
    package func beginRename(_ modelID: String, providerID: String) {
        editingModelProviderID = providerID
        editingModelID = modelID
        editingModelDraft = modelID
    }

    /// - Input: модель и провайдер.
    /// - Output: нет.
    /// - What: включает клонирование с черновиком `modelID-copy`.
    /// - Dependencies: `cloneModelProviderID`, `cloneSourceModelID`, `cloneModelDraft`.
    package func beginClone(_ modelID: String, providerID: String) {
        cloneModelProviderID = providerID
        cloneSourceModelID = modelID
        cloneModelDraft = modelID + "-copy"
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: сбрасывает состояние переименования.
    /// - Dependencies: `editingModelProviderID`, `editingModelID`, `editingModelDraft`.
    package func cancelRename() {
        editingModelProviderID = ""
        editingModelID = ""
        editingModelDraft = ""
    }

    /// - Input: модель и провайдер.
    /// - Output: нет.
    /// - What: применяет trimmed-имя, если оно изменилось, и сбрасывает режим.
    /// - Dependencies: `cancelRename`, `appState`.
    package func commitRename(modelID: String, providerID: String) {
        let renamed = editingModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelRename()
        guard !renamed.isEmpty, renamed != modelID else { return }
        appState.renameCustomModel(providerID: providerID, modelID: modelID, to: renamed)
    }

    /// - Input: исходная модель и провайдер.
    /// - Output: нет.
    /// - What: добавляет клон с trimmed-именем и сбрасывает черновики.
    /// - Dependencies: `cloneModelDraft`, `appState`.
    package func commitClone(sourceModelID: String, providerID: String) {
        let name = cloneModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        cloneSourceModelID = ""
        cloneModelProviderID = ""
        cloneModelDraft = ""
        guard !name.isEmpty, name != sourceModelID else { return }
        appState.cloneCustomModel(providerID: providerID, modelID: sourceModelID, newName: name)
    }

    /// - Input: `providerID`.
    /// - Output: нет.
    /// - What: добавляет trimmed-модель и очищает черновики.
    /// - Dependencies: `newModelDraft`, `newModelProviderID`, `appState`.
    package func commitAddModel(providerID: String) {
        let id = newModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        newModelDraft = ""
        newModelProviderID = ""
        guard !id.isEmpty else { return }
        appState.addCustomModel(providerID: providerID, modelID: id)
    }

    /// - Input: модель и провайдер.
    /// - Output: true, если идёт клонирование именно их.
    /// - What: сравнивает два поля состояния.
    /// - Dependencies: `cloneModelProviderID`, `cloneSourceModelID`.
    package func isEditingClone(modelID: String, providerID: String) -> Bool {
        cloneModelProviderID == providerID && cloneSourceModelID == modelID
    }

    /// - Input: id провайдера.
    /// - Output: доступные модели провайдера.
    /// - What: для web берёт модели конфига, иначе объединяет источники.
    /// - Dependencies: `webConfig`, `WebProviderConnectivity.models`, `appState`.
    package func models(for providerID: String) -> [String] {
        if let web = webConfig(for: providerID) {
            return WebProviderConnectivity.models(for: web)
        }
        if let local = localProvider(for: providerID) {
            return local.models
        }
        if let custom = customProvider(for: providerID) {
            return custom.models.sorted()
        }
        return ProviderSettingsLogic.models(
            for: providerID,
            in: appState.serverProviders,
            customProviders: appState.customProviders
        )
    }
}

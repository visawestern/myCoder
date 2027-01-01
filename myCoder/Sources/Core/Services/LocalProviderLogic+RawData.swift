import Foundation

/// Actual provider JSON and CRUD algorithms using the explicit byte owner.
extension LocalProviderLogic {
    /// - Input: provider rows and explicit raw Data owner.
    /// - Output: none.
    /// - What: preserve archived/unknown rows byte semantics, persist and post the existing provider change event.
    /// - Dependencies: ArchivedProviderRows, JSONEncoder, NotificationCenter.
    package static func save(_ providers: [LocalProviderConfig], storage: RawSettingsDataAccess) {
        if let proposed = try? JSONEncoder().encode(providers), // best-effort: provider encoding failure keeps the existing raw catalog.
           let data = ArchivedProviderRows.preserving(
               previous: storage.data(forKey: storageKey), proposed: proposed, typeKey: "kind",
               active: { LocalProviderKind(rawValue: $0)?.supportsDirectAPI == true }) {
            storage.set(data, forKey: storageKey)
        }
        NotificationCenter.default.post(name: .providersChanged, object: nil)
    }

    /// - Input: explicit raw Data owner.
    /// - Output: individually decoded provider rows.
    /// - What: preserve the original tolerant decoding and reserved retired identity policy.
    /// - Dependencies: JSONSerialization, LocalProviderConfig.
    package static func load(storage: RawSettingsDataAccess) -> [LocalProviderConfig] {
        guard let data = storage.data(forKey: storageKey),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { // best-effort: malformed catalog reads empty without erasing its saved bytes.
            return []
        }
        // Decode one entry at a time so a legacy provider kind that no longer
        // exists (localAgent / acp / openAICompatible) is dropped without
        // wiping every other configured local provider.
        let decoder = JSONDecoder()
        var providers: [LocalProviderConfig] = []
        for item in raw {
            guard let row = item as? [String: Any],
                  let itemData = try? JSONSerialization.data(withJSONObject: row) else { continue } // best-effort: invalid individual row cannot become a provider.
            if let provider = try? decoder.decode(LocalProviderConfig.self, from: itemData) { // best-effort: a failed active decode still falls through to reserved retired identity handling.
                providers.append(provider)
            } else if let id = row["id"] as? String, let tag = row["kind"] as? String,
                      let kind = LocalProviderKind(rawValue: tag), !kind.supportsDirectAPI {
                // Even a damaged old row reserves its ID; do not route it to a different account.
                providers.append(LocalProviderConfig(id: id, kind: kind, name: row["name"] as? String,
                                                     host: "", port: 0, isEnabled: false))
            }
        }
        return providers
    }

    /// - Input: edited supported provider and explicit owner.
    /// - Output: none.
    /// - What: insert or replace the exact existing provider.
    /// - Dependencies: same load/save Data boundary.
    package static func update(_ config: LocalProviderConfig, storage: RawSettingsDataAccess) {
        guard config.kind.supportsDirectAPI else { return }
        var providers = load(storage: storage)
        if let index = providers.firstIndex(where: { $0.id == config.id }) {
            providers[index] = config
        } else {
            providers.append(config)
        }
        save(providers, storage: storage)
    }

    /// - Input: provider ID and explicit owner.
    /// - Output: remaining rows.
    /// - What: remove only supported active configuration, retain archived evidence.
    /// - Dependencies: same load/save Data boundary.
    @discardableResult
    package static func remove(id: String, storage: RawSettingsDataAccess) -> [LocalProviderConfig] {
        var providers = load(storage: storage)
        providers.removeAll { $0.id == id && $0.kind.supportsDirectAPI }
        save(providers, storage: storage)
        return providers
    }

    /// - Input: existing provider ID, flag and explicit owner.
    /// - Output: none.
    /// - What: change only the supported existing row.
    /// - Dependencies: same load/save Data boundary.
    package static func setEnabled(id: String, isEnabled: Bool, storage: RawSettingsDataAccess) {
        var providers = load(storage: storage)
        guard let index = providers.firstIndex(where: { $0.id == id && $0.kind.supportsDirectAPI }) else { return }
        providers[index].isEnabled = isEnabled
        save(providers, storage: storage)
    }

    /// - Input: provider ID and explicit owner.
    /// - Output: current switch state.
    /// - What: read exact existing supported config; missing/retired yields false.
    /// - Dependencies: same load Data boundary.
    package static func isEnabled(id: String, storage: RawSettingsDataAccess) -> Bool {
        load(storage: storage).first(where: { $0.id == id && $0.kind.supportsDirectAPI })?.isEnabled ?? false
    }

    /// - Input: model ID, provider ID and explicit owner.
    /// - Output: none.
    /// - What: remove the requested model only from the supported existing provider.
    /// - Dependencies: same load/save Data boundary.
    package static func removeModel(_ modelID: String, from providerID: String, storage: RawSettingsDataAccess) {
        var providers = load(storage: storage)
        guard let index = providers.firstIndex(where: { $0.id == providerID && $0.kind.supportsDirectAPI }) else { return }
        providers[index].models.removeAll { $0 == modelID }
        save(providers, storage: storage)
    }
}

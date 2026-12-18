import Foundation

import MyCoderCore
import MyCoderStorage
/// Persistence for a provider's API-key pool (extra keys beyond the primary
/// `CustomProvider.apiKey`). Stored separately from the provider record so the
/// sensitive material never rides the Codable provider model.
///
/// Input: provider id + a list of keys + a UserDefaults domain.
/// Output: ordered, deduplicated, non-blank key list.
/// Dependencies: `UserDefaults` only.
package enum ProviderAPIKeyPoolStore {
    package static let storageKey = "com.mycoder.providerAPIKeyPool"
    /// Domain key that holds the custom-provider catalog (read-only use here).
    package static let providersKey = "com.mycoder.customProviders"

    /// Load one provider's extra keys; the primary key is NOT stored here.
    ///
    /// Input: provider id, defaults domain.
    /// Output: ordered non-blank pool keys (empty when none configured).
    /// Dependencies: `UserDefaults`.
    /// - Input: `providerID` — String, `defaults` — UserDefaults
    /// - Output: [String]
    /// - What: Load one provider's extra keys; the primary key is NOT stored here.
    /// - Dependencies: `UserDefaults`, `JSONDecoder`, `SecretRedactor.register`
    package static func load(providerID: String, defaults: UserDefaults = .standard) -> [String] {
        guard let data = defaults.data(forKey: storageKey),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data),
              let pool = map[providerID] else {
            return []
        }
        let cleaned = pool.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // Запомнить ключи для маскирования в логах и консоли (книга, п. 8.1).
        cleaned.forEach { SecretRedactor.register($0) }
        return cleaned
    }

    /// Save one provider's pool: blank entries dropped, duplicates removed,
    /// order preserved paving the primary key first as written by the caller.
    ///
    /// Input: provider id, keys, defaults domain.
    /// Output: none (writes to storage).
    /// Dependencies: `UserDefaults`.
    /// - Input: `providerID` — String, `pool` — [String], `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Save one provider's pool: blank entries dropped, duplicates removed, order preserved paving the primary key first as written by the caller.
    /// - Dependencies: `UserDefaults`, `JSONDecoder`, `SecretRedactor.register`, `JSONEncoder`
    package static func save(providerID: String, pool: [String], defaults: UserDefaults = .standard) {
        var map: [String: [String]] = [:]
        if let data = defaults.data(forKey: storageKey),
           let existing = try? JSONDecoder().decode([String: [String]].self, from: data) {
            map = existing
        }
        let cleaned = pool
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = cleaned.filter { seen.insert($0).inserted }
        unique.forEach { SecretRedactor.register($0) }
        if unique.isEmpty {
            map.removeValue(forKey: providerID)
        } else {
            map[providerID] = unique
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: storageKey)
        }
    }

    /// Remove a provider's pool entirely.
    ///
    /// Input: provider id, defaults domain. Output: none. Dependencies: `save`.
    /// - Input: `providerID` — String, `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Remove a provider's pool entirely.
    /// - Dependencies: `UserDefaults`
    package static func remove(providerID: String, defaults: UserDefaults = .standard) {
        save(providerID: providerID, pool: [], defaults: defaults)
    }
}

/// Read-only access to the custom provider catalog from UserDefaults. API keys
/// are stripped on save; `getSecureAPIKey()` restores the working key.
///
/// Input: defaults domain.
/// Output: decoded providers (empty when absent or corrupt).
/// Dependencies: `CustomProvider`, `UserDefaults`.
package enum CustomProviderCatalogStore {
    /// - Input: `defaults` — хранилище настроек.
    /// - Output: сохранённые провайдеры или пустой массив.
    /// - What: декодирует JSON по ключу провайдеров, молча отдавая пусто при ошибке.
    /// - Dependencies: `providersKey`, `JSONDecoder`, `CustomProvider`.
    package static func load(defaults: UserDefaults = .standard) -> [CustomProvider] {
        guard let data = defaults.data(forKey: ProviderAPIKeyPoolStore.providersKey),
              let providers = try? JSONDecoder().decode([CustomProvider].self, from: data) else {
            return []
        }
        return providers
    }
}

import Foundation

import MyCoderCore
import MyCoderStorage
package enum DisabledModelStore {
    package static let storageKey = "com.mycoder.disabledModels"

    /// - Input: id провайдера, defaults.
    /// - Output: отключённые модели провайдера.
    /// - What: читает словарь из storageKey.
    /// - Dependencies: `storageKey`, `UserDefaults`.
    package static func disabledModels(for providerID: String, defaults: UserDefaults = .standard) -> Set<String> {
        guard let stored = defaults.dictionary(forKey: storageKey) as? [String: [String]] else { return [] }
        return Set(stored[providerID] ?? [])
    }

    /// - Input: id провайдера/модели, defaults.
    /// - Output: true, если модель отключена.
    /// - What: проверяет членство в множестве.
    /// - Dependencies: `disabledModels`.
    package static func isDisabled(providerID: String, modelID: String, defaults: UserDefaults = .standard) -> Bool {
        disabledModels(for: providerID, defaults: defaults).contains(modelID)
    }

    /// - Input: флаг, id провайдера/модели, defaults.
    /// - Output: нет.
    /// - What: добавляет/убирает модель и сохраняет словарь.
    /// - Dependencies: `storageKey`, `UserDefaults`.
    package static func setDisabled(
        _ disabled: Bool,
        providerID: String,
        modelID: String,
        defaults: UserDefaults = .standard
    ) {
        var stored = defaults.dictionary(forKey: storageKey) as? [String: [String]] ?? [:]
        var models = Set(stored[providerID] ?? [])
        if disabled {
            models.insert(modelID)
        } else {
            models.remove(modelID)
        }
        if models.isEmpty {
            stored.removeValue(forKey: providerID)
        } else {
            stored[providerID] = Array(models).sorted()
        }
        if stored.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(stored, forKey: storageKey)
        }
    }

    /// - Input: id провайдера, defaults.
    /// - Output: нет.
    /// - What: удаляет провайдера из словаря (или весь ключ, если пусто).
    /// - Dependencies: `storageKey`, `UserDefaults`.
    package static func clear(providerID: String, defaults: UserDefaults = .standard) {
        var stored = defaults.dictionary(forKey: storageKey) as? [String: [String]] ?? [:]
        stored.removeValue(forKey: providerID)
        if stored.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(stored, forKey: storageKey)
        }
    }
}

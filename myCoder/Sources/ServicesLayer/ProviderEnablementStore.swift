import Foundation

import MyCoderCore
import MyCoderStorage
/// Persisted enable/disable state for providers that have no native flag of
/// their own (server catalog rows and web providers). Custom and local
/// providers keep using their own `isEnabled` field.
package enum ProviderEnablementStore {
    package static let storageKey = "com.mycoder.disabledProviders"

    /// Provider ids the user switched off.
    /// - Input: `defaults` — UserDefaults
    /// - Output: Set<String>
    /// - What: Provider ids the user switched off.
    /// - Dependencies: `UserDefaults`
    package static func disabledIDs(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: storageKey) ?? [])
    }

    /// - Input: `providerID`; `defaults`.
    /// - Output: true, если провайдер в списке отключённых.
    /// - What: читает сохранённый список.
    /// - Dependencies: `disabledIDs`.
    package static func isDisabled(_ providerID: String, defaults: UserDefaults = .standard) -> Bool {
        disabledIDs(defaults: defaults).contains(providerID)
    }

    /// - Input: `disabled`; `providerID`; `defaults`.
    /// - Output: нет.
    /// - What: добавляет или убирает провайдера из отключённых.
    /// - Dependencies: `disabledIDs`.
    package static func setDisabled(
        _ disabled: Bool,
        providerID: String,
        defaults: UserDefaults = .standard
    ) {
        var ids = disabledIDs(defaults: defaults)
        if disabled {
            ids.insert(providerID)
        } else {
            ids.remove(providerID)
        }
        if ids.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(ids.sorted(), forKey: storageKey)
        }
        NotificationCenter.default.post(name: .providersChanged, object: nil)
    }

    /// Forget a provider entirely (used when the provider row is deleted).
    /// - Input: `providerID` — String, `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Forget a provider entirely (used when the provider row is deleted).
    /// - Dependencies: `UserDefaults`
    package static func clear(providerID: String, defaults: UserDefaults = .standard) {
        setDisabled(false, providerID: providerID, defaults: defaults)
    }
}

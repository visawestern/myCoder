import Foundation

/// Живые ограничения и настройки одного аккаунта провайдеров. Владелец
/// процесса передаёт один экземпляр всем окнам этого аккаунта; самостоятельные
/// движки получают свои экземпляры даже при одинаковых идентификаторах API.
/// Здесь нет разрешений инструментов, подтверждений и состояния хода.
@MainActor
package final class AppProviderAccountScope {
    package let quota = QuotaGate()
    package let cooldowns = ModelCooldownStore()
    package let health = ProviderHealthStore()
    package let internalModels: InternalModelStore

    /// - Input: настройки владельца списка внутренних моделей.
    /// - Output: независимые ограничения и уже сохранённый список этого владельца.
    /// - What: создаёт единственный набор на явно переданный аккаунт.
    /// - Dependencies: `InternalModelStore`.
    package init(defaults: UserDefaults = .standard) {
        internalModels = InternalModelStore(defaults: defaults)
    }

    /// - Input: an already owned internal-model store.
    /// - Output: one provider scope with that exact store and new quota/health state.
    /// - What: allows a standalone in-memory scope without consulting process preferences.
    /// - Dependencies: InternalModelStore.
    package init(internalModels: InternalModelStore) {
        self.internalModels = internalModels
    }
}

import Foundation
import MyCoderCore

/// Доступ к ключу провайдера через хранилище ключей (Storage): вынесено
/// из AppState+Database швом раунда 3 — Services-слой обращается к
/// `CustomProvider.getSecureAPIKey()`, а AppState ему недоступен.
extension CustomProvider {
    /// Получить API key из хранилища ключей вместо plain storage.
    /// Fallback на plain apiKey для обратной совместимости после миграции.
    /// - Input: нет (использует `id` и `apiKey` провайдера).
    /// - Output: ключ из хранилища или legacy `apiKey`; nil, если ключа нет.
    /// - What: сначала читает secure store, затем падает обратно на plain storage.
    /// - Dependencies: `DatabaseBridge.shared.getProviderAPIKey`.
    package func getSecureAPIKey() -> String? {
        if let apiKeyStoreKey = DatabaseBridge.shared.getProviderAPIKey(providerId: self.id) {
            return apiKeyStoreKey
        }
        // Existing production fallback, unchanged by the opt-in fixture.
        return apiKey.isEmpty ? nil : apiKey
    }

    /// Only a verified absence from the explicit owner permits the existing
    /// in-memory provider fallback; unbound or retired owners deny it as well.
    /// - Input: explicit database bridge and this provider record.
    /// - Output: stored API key, legitimate inline fallback, or nil.
    /// - What: Permits inline fallback only after proven absence from the supplied owner; refuses unavailable ownership.
    /// - Dependencies: ProviderAPIKeyStore.readOwnedAPIKey.
    package func getSecureAPIKey(in bridge: DatabaseBridge) -> String? {
        do {
            if let stored = try bridge.apiKeyStore.readOwnedAPIKey(for: id) {
                return stored
            }
            return apiKey.isEmpty ? nil : apiKey
        } catch {
            return nil
        }
    }
}

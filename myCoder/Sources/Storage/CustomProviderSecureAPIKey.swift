import Foundation
import MyCoderCore

/// Доступ к ключу провайдера через хранилище ключей (Storage): вынесено
/// из AppState+Database швом раунда 3 — Services-слой обращается к
/// `CustomProvider.getSecureAPIKey()`, а AppState ему недоступен.
extension CustomProvider {
    /// Получить API key из хранилища ключей вместо plain storage.
    /// Fallback на plain apiKey для обратной совместимости после миграции.
    package func getSecureAPIKey() -> String? {
        if let apiKeyStoreKey = DatabaseBridge.shared.getProviderAPIKey(providerId: self.id) {
            return apiKeyStoreKey
        }
        // Fallback to plain storage for backward compatibility
        return apiKey.isEmpty ? nil : apiKey
    }
}

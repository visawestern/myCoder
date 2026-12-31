import Foundation
import MyCoderCore

/// Ключи провайдеров, полнотекстовый поиск и обслуживание базы.
extension DatabaseBridge {

    // MARK: - Provider & API Key Management

    /// Миграция провайдеров в БД + API keys в UserDefaults
    /// - Input: настроенные провайдеры.
    /// - Output: нет; ошибки записи идут в лог.
    /// - What: переносит непустые ключи провайдеров в хранилище ключей.
    /// - Dependencies: `ProviderAPIKeyStore`.
    package func migrateProvidersToSecureStorage(providers: [CustomProvider]) {
        for provider in providers {
            // Save API key to UserDefaults
            let apiKey = provider.apiKey
            if !apiKey.isEmpty {
                do {
                    try apiKeyStore.saveAPIKey(apiKey, for: provider.id)
                   AppLog.append("✅ Migrated API key for provider: \(provider.id)")
                } catch {
                   AppLog.append("❌ Failed to migrate API key for \(provider.id): \(error)")
                }
            }
            
            // Save provider metadata to DB (future implementation)
            // Provider table insert here
        }
    }

    /// Получить API key провайдера из UserDefaults
    /// - Input: id провайдера.
    /// - Output: ключ или nil, если его нет или чтение не удалось.
    /// - What: чтение ключа из UserDefaults.
    /// - Dependencies: `ProviderAPIKeyStore`.
    package func getProviderAPIKey(providerId: String) -> String? {
        guard apiKeyStore.hasAPIKey(for: providerId) else { return nil }
        do {
            return try apiKeyStore.getAPIKey(for: providerId)
        } catch {
           AppLog.append("⚠️ Failed to read API key for provider \(providerId): \(error)")
            return nil
        }
    }

    /// Проверить наличие API key
    /// - Input: id провайдера.
    /// - Output: true, если ключ сохранён.
    /// - What: проверка без чтения значения.
    /// - Dependencies: `ProviderAPIKeyStore`.
    package func hasProviderAPIKey(providerId: String) -> Bool {
        apiKeyStore.hasAPIKey(for: providerId)
    }

    /// Сохранить новый API key
    /// - Input: id провайдера и ключ.
    /// - Output: нет; ошибка записи идёт в лог.
    /// - What: сохраняет ключ.
    /// - Dependencies: `ProviderAPIKeyStore`.
    package func saveProviderAPIKey(providerId: String, apiKey: String) {
        do {
            try apiKeyStore.saveAPIKey(apiKey, for: providerId)
        } catch {
           AppLog.append("❌ Failed to save API key: \(error)")
        }
    }

    /// Удалить API key провайдера
    /// - Input: id провайдера.
    /// - Output: нет; ошибка идёт в лог.
    /// - What: удаляет ключ.
    /// - Dependencies: `ProviderAPIKeyStore`.
    package func deleteProviderAPIKey(providerId: String) {
        do {
            try apiKeyStore.deleteAPIKey(for: providerId)
        } catch {
           AppLog.append("❌ Failed to delete API key: \(error)")
        }
    }

    // MARK: - Full-Text Search

    /// Поиск сообщений через FTS5
    /// - Input: текст поиска.
    /// - Output: до 50 id найденных сообщений; при ошибке пусто.
    /// - What: полнотекстовый поиск FTS5 по базе программы.
    /// - Dependencies: `DatabaseManager.searchMessages`.
    package func searchMessages(query: String) -> [String] {
        do {
            return try db.searchMessages(query: query, limit: 50)
        } catch {
           AppLog.append("❌ Search failed: \(error)")
            return []
        }
    }

    // MARK: - Maintenance

    /// Выполнить maintenance если нужно (vacuum раз в неделю)
    /// - Input: нет.
    /// - Output: нет.
    /// - What: обслуживание базы (VACUUM не чаще раза в неделю).
    /// - Dependencies: `DatabaseManager.performMaintenanceIfNeeded`.
    package func performMaintenanceIfNeeded() {
        db.performMaintenanceIfNeeded()
    }

    /// - Input: caller-owned defaults suite and current time.
    /// - Output: whether the database maintenance pass finished.
    /// - What: forwards the explicit, awaited maintenance to this bridge's database.
    /// - Dependencies: DatabaseManager.performMaintenanceIfNeeded.
    package func performMaintenanceIfNeeded(defaultsSuiteName: String, now: Date) async -> Bool {
        await db.performMaintenanceIfNeeded(defaultsSuiteName: defaultsSuiteName, now: now)
    }
}

import Foundation

/// Хранилище API-ключей провайдеров в UserDefaults, без Keychain и без
/// запросов доступа (решение владельца, аудит 2026-11-26; подтверждено в D7
/// аудита 2026-12-11).
///
/// Ключи лежат открытым текстом в plist настроек приложения
/// (~/Library/Preferences, права только у пользователя). Их видят процессы,
/// запущенные под тем же пользователем, и резервные копии этого каталога.
/// Переход на Keychain — отдельное решение владельца, не молчаливая правка.
///
/// Ключи живут в `UserDefaults`, поэтому экземпляр создаётся по месту,
/// без общего синглтона. По умолчанию используется штатный домен приложения.
package final class ProviderAPIKeyStore: Sendable {
    private let defaultsSuiteName: String?

    private var defaults: UserDefaults {
        guard let defaultsSuiteName else { return .standard }
        guard let suite = UserDefaults(suiteName: defaultsSuiteName) else {
            preconditionFailure("Could not open the specified defaults suite")
        }
        return suite
    }

    /// - Input: нет.
    /// - Output: доступ к ключам в штатных настройках приложения.
    /// - What: сохраняет стандартный домен для обычного вызова.
    /// - Dependencies: UserDefaults.standard.
    package init() {
        defaultsSuiteName = nil
    }

    /// - Input: имя изолированного домена.
    /// - Output: доступ к ключам только в выбранных настройках.
    /// - What: не даёт тестовой записи попасть в стандартный домен.
    /// - Dependencies: UserDefaults.
    package init(defaultsSuiteName: String) {
        self.defaultsSuiteName = defaultsSuiteName
    }
    
    /// - Input: имя поля.
    /// - Output: строка из выбранного домена или nil.
    /// - What: явный домен не наследует значения аргументов и общих настроек.
    /// - Dependencies: defaults, UserDefaults.persistentDomain(forName:).
    private func storedString(forKey key: String) -> String? {
        guard let defaultsSuiteName else { return defaults.string(forKey: key) }
        return defaults.persistentDomain(forName: defaultsSuiteName)?[key] as? String
    }

    /// - Input: ключ и id провайдера.
    /// - Output: нет.
    /// - What: пишет ключ в defaults по `api_key_<id>`.
    /// - Dependencies: `defaults`.
    package func saveAPIKey(_ key: String, for providerId: String) throws {
        SecretRedactor.register(key)
        defaults.set(key, forKey: "api_key_\(providerId)")
    }
    
    /// - Input: id провайдера.
    /// - Output: сохранённый ключ.
    /// - What: бросает notFound, если ключа нет.
    /// - Dependencies: `defaults`, `ProviderAPIKeyError`.
    package func getAPIKey(for providerId: String) throws -> String {
        guard let key = storedString(forKey: "api_key_\(providerId)") else {
            throw ProviderAPIKeyError.notFound
        }
        SecretRedactor.register(key)
        return key
    }
    
    /// - Input: id провайдера.
    /// - Output: нет.
    /// - What: удаляет ключ из defaults.
    /// - Dependencies: `defaults`.
    package func deleteAPIKey(for providerId: String) throws {
        defaults.removeObject(forKey: "api_key_\(providerId)")
    }
    
    /// - Input: id провайдера.
    /// - Output: true, если ключ сохранён.
    /// - What: проверяет наличие в defaults.
    /// - Dependencies: `defaults`.
    package func hasAPIKey(for providerId: String) -> Bool {
        storedString(forKey: "api_key_\(providerId)") != nil
    }
    
    /// - Input: нет.
    /// - Output: id всех сохранённых провайдеров.
    /// - What: фильтрует ключи `api_key_` и срезает префикс.
    /// - Dependencies: `defaults.dictionaryRepresentation`.
    package func getAllProviderIDs() -> [String] {
        let dict = defaultsSuiteName.map { defaults.persistentDomain(forName: $0) ?? [:] }
            ?? defaults.dictionaryRepresentation()
        return dict.keys.compactMap { key in
            guard key.hasPrefix("api_key_") else { return nil }
            return String(key.dropFirst("api_key_".count))
        }
    }
    
    // MARK: - Local provider passwords
    /// - Input: секрет и идентификатор.
    /// - Output: нет.
    /// - What: пишет секрет в defaults по `secret_<id>`.
    /// - Dependencies: `defaults`.
    package func saveSecret(_ secret: String, identifier: String) throws {
        SecretRedactor.register(secret)
        defaults.set(secret, forKey: "secret_\(identifier)")
    }
    
    /// - Input: идентификатор.
    /// - Output: сохранённый секрет.
    /// - What: бросает notFound, если секрета нет.
    /// - Dependencies: `defaults`, `ProviderAPIKeyError`.
    package func getSecret(identifier: String) throws -> String {
        guard let secret = storedString(forKey: "secret_\(identifier)") else {
            throw ProviderAPIKeyError.notFound
        }
        SecretRedactor.register(secret)
        return secret
    }
    
    /// - Input: идентификатор.
    /// - Output: нет.
    /// - What: удаляет секрет из defaults.
    /// - Dependencies: `defaults`.
    package func deleteSecret(identifier: String) throws {
        defaults.removeObject(forKey: "secret_\(identifier)")
    }
}

package enum ProviderAPIKeyError: Error, LocalizedError {
    case notFound
    case decodingError
    case encodingError
    case saveFailed(status: Int)
    case deleteFailed(status: Int)
    case queryFailed(status: Int)
    
    package var errorDescription: String? {
        switch self {
        case .notFound:
            return "Item not found"
        case .decodingError:
            return "Failed to decode data"
        case .encodingError:
            return "Failed to encode data"
        case .saveFailed(let status):
            return "Failed to save (status: \(status))"
        case .deleteFailed(let status):
            return "Failed to delete (status: \(status))"
        case .queryFailed(let status):
            return "Query failed (status: \(status))"
        }
    }
}

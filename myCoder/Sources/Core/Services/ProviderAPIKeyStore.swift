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
    private let ownedBackend: (any ProviderCredentialBackend)?

    private var defaults: UserDefaults {
        precondition(ownedBackend == nil, "Explicit backend cannot fall back to defaults")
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
        ownedBackend = nil
    }

    /// - Input: имя изолированного домена.
    /// - Output: доступ к ключам только в выбранных настройках.
    /// - What: не даёт тестовой записи попасть в стандартный домен.
    /// - Dependencies: UserDefaults.
    package init(defaultsSuiteName: String) {
        self.defaultsSuiteName = defaultsSuiteName
        ownedBackend = nil
    }

    /// Own a supplied credential backend explicitly. No global preference read
    /// or import. Existing app constructors are not switched by this atom.
    package init(ownedBackend: any ProviderCredentialBackend) {
        defaultsSuiteName = nil
        self.ownedBackend = ownedBackend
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
        if let ownedBackend {
            try ownedBackend.store(key, kind: .apiKey, identifier: providerId)
        } else {
            defaults.set(key, forKey: "api_key_\(providerId)")
        }
    }
    
    /// - Input: id провайдера.
    /// - Output: сохранённый ключ.
    /// - What: бросает notFound, если ключа нет.
    /// - Dependencies: `defaults`, `ProviderAPIKeyError`.
    package func getAPIKey(for providerId: String) throws -> String {
        let stored = if let ownedBackend {
            try ownedBackend.value(kind: .apiKey, identifier: providerId)
        } else {
            storedString(forKey: "api_key_\(providerId)")
        }
        guard let key = stored else {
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
        if let ownedBackend {
            try ownedBackend.remove(kind: .apiKey, identifier: providerId)
        } else {
            defaults.removeObject(forKey: "api_key_\(providerId)")
        }
    }
    
    /// - Input: id провайдера.
    /// - Output: true, если ключ сохранён.
    /// - What: проверяет наличие в defaults.
    /// - Dependencies: `defaults`.
    package func hasAPIKey(for providerId: String) -> Bool {
        if let ownedBackend {
            return (try? ownedBackend.value(kind: .apiKey, identifier: providerId)) != nil // best-effort: legacy boolean inspection preserves false on unavailable owner; use containsOwnedAPIKey for typed failure.
        }
        return storedString(forKey: "api_key_\(providerId)") != nil
    }
    
    /// - Input: нет.
    /// - Output: id всех сохранённых провайдеров.
    /// - What: фильтрует ключи `api_key_` и срезает префикс.
    /// - Dependencies: `defaults.dictionaryRepresentation`.
    package func getAllProviderIDs() -> [String] {
        if let ownedBackend {
            // Legacy nonthrowing API. Use readOwnedProviderIDs to distinguish
            // an unavailable database from the empty list.
            return (try? ownedBackend.apiKeyIdentifiers()) ?? [] // best-effort: legacy list inspection preserves an empty result on unavailable owner; use readOwnedProviderIDs for typed failure.
        }
        let dict = defaultsSuiteName.map { defaults.persistentDomain(forName: $0) ?? [:] }
            ?? defaults.dictionaryRepresentation()
        return dict.keys.compactMap { key in
            guard key.hasPrefix("api_key_") else { return nil }
            return String(key.dropFirst("api_key_".count))
        }
    }
    
    /// Explicit backend callers can distinguish a stale/unavailable DB owner
    /// from a genuinely empty set instead of silently assuming no credentials.
    /// - Input: none; uses the explicitly supplied owner.
    /// - Output: API-key identifiers; throws when no explicit owner is available.
    /// - What: Distinguishes an unavailable database from an empty set.
    /// - Dependencies: ProviderCredentialBackend.apiKeyIdentifiers.
    package func readOwnedProviderIDs() throws -> [String] {
        guard let ownedBackend else { throw ProviderCredentialOwnerError.notExplicitOwner }
        return try ownedBackend.apiKeyIdentifiers()
    }

    /// Distinguish an unavailable explicit owner from a missing credential.
    /// - Input: exact provider identifier.
    /// - Output: true when its API key is present; throws on an unavailable owner.
    /// - What: Uses explicit typed lookup instead of an ambiguous nonthrowing fallback.
    /// - Dependencies: readOwnedAPIKey.
    package func containsOwnedAPIKey(for providerID: String) throws -> Bool {
        try readOwnedAPIKey(for: providerID) != nil
    }

    /// Reject a legacy/unbound object before any standard preference access.
    /// - Input: none; checks this instance.
    /// - Output: none, or throws notExplicitOwner.
    /// - What: Denies a legacy or unbound store without reading standard preferences.
    /// - Dependencies: ProviderCredentialOwnerError.
    package func requireExplicitBackend() throws {
        guard ownedBackend != nil else { throw ProviderCredentialOwnerError.notExplicitOwner }
    }

    /// Missing value is nil; unavailable/retired owner is an error, never a fallback.
    /// - Input: exact provider identifier.
    /// - Output: credential or nil when absent; throws on unavailable ownership.
    /// - What: Reads only the explicit API-key namespace and registers a returned secret for redaction.
    /// - Dependencies: ProviderCredentialBackend.value, SecretRedactor.
    package func readOwnedAPIKey(for providerID: String) throws -> String? {
        guard let ownedBackend else { throw ProviderCredentialOwnerError.notExplicitOwner }
        let value = try ownedBackend.value(kind: .apiKey, identifier: providerID)
        SecretRedactor.register(value)
        return value
    }

    /// Typed local-password lookup with the same explicit owner/error boundary.
    /// - Input: exact local-password identifier.
    /// - Output: secret or nil when absent; throws on unavailable ownership.
    /// - What: Reads only the explicit secret namespace and registers a returned secret for redaction.
    /// - Dependencies: ProviderCredentialBackend.value, SecretRedactor.
    package func readOwnedSecret(identifier: String) throws -> String? {
        guard let ownedBackend else { throw ProviderCredentialOwnerError.notExplicitOwner }
        let value = try ownedBackend.value(kind: .secret, identifier: identifier)
        SecretRedactor.register(value)
        return value
    }

    // MARK: - Local provider passwords
    /// - Input: секрет и идентификатор.
    /// - Output: нет.
    /// - What: пишет секрет в defaults по `secret_<id>`.
    /// - Dependencies: `defaults`.
    package func saveSecret(_ secret: String, identifier: String) throws {
        SecretRedactor.register(secret)
        if let ownedBackend {
            try ownedBackend.store(secret, kind: .secret, identifier: identifier)
        } else {
            defaults.set(secret, forKey: "secret_\(identifier)")
        }
    }
    
    /// - Input: идентификатор.
    /// - Output: сохранённый секрет.
    /// - What: бросает notFound, если секрета нет.
    /// - Dependencies: `defaults`, `ProviderAPIKeyError`.
    package func getSecret(identifier: String) throws -> String {
        let stored = if let ownedBackend {
            try ownedBackend.value(kind: .secret, identifier: identifier)
        } else {
            storedString(forKey: "secret_\(identifier)")
        }
        guard let secret = stored else {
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
        if let ownedBackend {
            try ownedBackend.remove(kind: .secret, identifier: identifier)
        } else {
            defaults.removeObject(forKey: "secret_\(identifier)")
        }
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

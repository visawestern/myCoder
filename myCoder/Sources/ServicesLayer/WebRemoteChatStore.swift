import Foundation

import MyCoderCore
import MyCoderStorage
/// Stable local identity for one remote provider conversation.
package struct WebRemoteChatKey: Codable, Equatable, Hashable, Sendable {
    package let providerID: String
    package let activeSessionID: String
    package let projectID: String
    package let localChatID: String

    package init(providerID: String, activeSessionID: String, projectID: String, localChatID: String) {
        self.providerID = providerID
        self.activeSessionID = activeSessionID
        self.projectID = projectID
        self.localChatID = localChatID
    }

    /// Collision-safe persistence identity. The previous `::`-joined key was
    /// ambiguous when any user/project/session identifier contained `::`.
    package var storageKey: String {
        let payload = [providerID, activeSessionID, projectID, localChatID]
        guard let data = try? JSONEncoder().encode(payload) else {
            return payload.map { $0.isEmpty ? "-" : $0 }.joined(separator: "::")
        }
        return data.base64EncodedString()
    }

    /// Legacy key retained only to migrate dictionaries written before the
    /// collision-safe encoding was introduced.
    package var legacyStorageKey: String {
        [providerID, activeSessionID, projectID, localChatID]
            .map { $0.isEmpty ? "-" : $0 }
            .joined(separator: "::")
    }
}

package struct WebRemoteChatMapping: Codable, Equatable, Sendable {
    package let key: WebRemoteChatKey
    package let remoteChatID: String
    package let remoteURL: String
    package var verifiedTitle: String?
    package let createdAt: Date
    package var lastUsedAt: Date
    package var status: String

    package init(key: WebRemoteChatKey,
         remoteChatID: String,
         remoteURL: String,
         verifiedTitle: String? = nil,
         createdAt: Date = Date(),
         lastUsedAt: Date = Date(),
         status: String = "verified") {
        self.key = key
        self.remoteChatID = remoteChatID
        self.remoteURL = remoteURL
        self.verifiedTitle = verifiedTitle
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.status = status
    }
}

package enum WebRemoteChatStore {
    package static let storageKey = "com.mycoder.webRemoteChatMappings"

    /// - Input: `defaults`.
    /// - Output: сохранённые mapping-и или [:] при ошибке.
    /// - What: декодирует JSON по storageKey.
    /// - Dependencies: `storageKey`, `JSONDecoder`.
    package static func loadAll(defaults: UserDefaults = .standard) -> [String: WebRemoteChatMapping] {
        guard let data = defaults.data(forKey: storageKey),
              let mappings = try? JSONDecoder().decode([String: WebRemoteChatMapping].self, from: data) else {
            return [:]
        }
        var normalized: [String: WebRemoteChatMapping] = [:]
        for mapping in mappings.values {
            normalized[mapping.key.storageKey] = mapping
        }
        if Set(normalized.keys) != Set(mappings.keys),
           let migrated = try? JSONEncoder().encode(normalized) {
            defaults.set(migrated, forKey: storageKey)
        }
        return normalized
    }

    /// - Input: ключ и defaults.
    /// - Output: mapping или nil.
    /// - What: ищет по storageKey в loadAll.
    /// - Dependencies: `loadAll`.
    package static func mapping(for key: WebRemoteChatKey,
                        defaults: UserDefaults = .standard) -> WebRemoteChatMapping? {
        loadAll(defaults: defaults)[key.storageKey]
    }

    /// - Input: mapping и defaults.
    /// - Output: нет.
    /// - What: кладёт mapping по ключу и сохраняет JSON.
    /// - Dependencies: `loadAll`, `JSONEncoder`, `storageKey`.
    package static func upsert(_ mapping: WebRemoteChatMapping,
                       defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        all[mapping.key.storageKey] = mapping
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storageKey)
        }
    }

    /// - Input: ключ и defaults.
    /// - Output: нет.
    /// - What: удаляет mapping по ключу и сохраняет.
    /// - Dependencies: `loadAll`, `JSONEncoder`, `storageKey`.
    package static func remove(for key: WebRemoteChatKey,
                       defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        all.removeValue(forKey: key.storageKey)
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storageKey)
        }
    }

    /// - Input: провайдер, активная сессия, defaults.
    /// - Output: нет.
    /// - What: удаляет mappings провайдера, не трогая активную сессию.
    /// - Dependencies: `loadAll`, `JSONEncoder`, `storageKey`.
    package static func clear(providerID: String,
                      activeSessionID: String? = nil,
                      defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        all = all.filter { _, mapping in
            guard mapping.key.providerID == providerID else { return true }
            guard let activeSessionID else { return false }
            return mapping.key.activeSessionID != activeSessionID
        }
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

import Foundation

import MyCoderCore
import MyCoderStorage
package enum AppConfigurationBackupStore {
    /// - Input: defaults, URL назначения, дата, записи реестра (или nil).
    /// - Output: true, если бэкап записан.
    /// - What: собирает реестр и настройки и сохраняет bundle на диск.
    /// - Dependencies: `AppConfigurationBackupLogic`, `encodeRegistry`, `ProjectRegistryStore`.
    package static func export(
        defaults: UserDefaults,
        to destination: URL,
        now: Date = Date(),
        // Registry source injectable for tests: `ProjectRegistryStore.load()`
        // reads the process-wide registry, and a parallel suite mutating it
        // between the store's read and the test's own load() made the
        // round-trip comparison racy (чunk 5 flake 2026-11-21
        // AppConfigurationBackupStoreTests).
        registry: [ProjectRegistryEntry]? = nil
    ) -> Bool {
        let registry = registry ?? ProjectRegistryStore.load()
        let settings = AppSettings.load(from: defaults)
        guard let registryJSON = try? encodeRegistry(registry),
              let settingsJSON = try? JSONEncoder().encode(settings),
              let data = AppConfigurationBackupLogic.encode(
                  registryJSON: registryJSON,
                  settingsJSON: settingsJSON,
                  exportedAt: now
              ) else { return false }
        do {
            try data.write(to: destination, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    package static func `import`(
        from source: URL,
        defaults: UserDefaults,
        store: DatabaseManager = .shared
    ) -> Bool {
        guard let data = try? Data(contentsOf: source),
              let bundle = AppConfigurationBackupLogic.decode(data: data),
              let registry = try? decodeRegistry(bundle.registryJSON),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: bundle.settingsJSON) else {
            return false
        }
        do {
            let normalizedRegistry = ProjectRegistryLogic.deduplicated(registry)
            try ProjectRegistryStore.replace(normalizedRegistry, store: store)
            settings.save(to: defaults)
            return true
        } catch {
            return false
        }
    }

    /// - Input: записи реестра.
    /// - Output: pretty JSON с ISO8601-датами и сортировкой ключей.
    /// - What: кодирует документ проектов.
    /// - Dependencies: `ProjectRegistryDocument`, `JSONEncoder`.
    private static func encodeRegistry(_ entries: [ProjectRegistryEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(ProjectRegistryDocument(projects: entries))
    }

    /// - Input: JSON-данные реестра.
    /// - Output: записи проектов; бросает при неверном формате.
    /// - What: декодирует ISO8601-даты и достаёт projects.
    /// - Dependencies: `ProjectRegistryDocument`, `JSONDecoder`.
    private static func decodeRegistry(_ data: Data) throws -> [ProjectRegistryEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ProjectRegistryDocument.self, from: data).projects
    }
}

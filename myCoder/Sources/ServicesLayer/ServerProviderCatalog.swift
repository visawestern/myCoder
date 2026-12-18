import Foundation

import MyCoderCore
import MyCoderStorage
/// Persisted snapshot of the OpenCode serve provider catalog plus the last
/// server address. Background work (internal models) runs without an AppState
/// reference, so it needs the catalog and endpoint to resolve server-provided
/// models after the app restarts.
package enum ServerProviderCatalogStore {
    package static let storageKey = "com.mycoder.serverProviders"
    package static let hostKey = "com.mycoder.serverHost"
    package static let portKey = "com.mycoder.serverPort"

    /// - Input: провайдеры и defaults.
    /// - Output: нет.
    /// - What: кодирует JSON и пишет по ключу хранилища.
    /// - Dependencies: `storageKey`, `JSONEncoder`.
    package static func save(_ providers: [MimoProviderResponse], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(providers) else { return }
        defaults.set(data, forKey: storageKey)
    }

    /// - Input: `defaults`.
    /// - Output: сохранённые провайдеры или [].
    /// - What: декодирует JSON по ключу хранилища.
    /// - Dependencies: `storageKey`, `JSONDecoder`, `MimoProviderResponse`.
    package static func load(defaults: UserDefaults = .standard) -> [MimoProviderResponse] {
        guard let data = defaults.data(forKey: storageKey),
              let providers = try? JSONDecoder().decode([MimoProviderResponse].self, from: data) else {
            return []
        }
        return providers
    }

    /// - Input: host, port, defaults.
    /// - Output: нет.
    /// - What: сохраняет адрес подключения.
    /// - Dependencies: `hostKey`, `portKey`.
    package static func saveConnection(host: String, port: Int, defaults: UserDefaults = .standard) {
        defaults.set(host, forKey: hostKey)
        defaults.set(port, forKey: portKey)
    }

    /// - Input: `defaults`.
    /// - Output: `http://host:port`.
    /// - What: берёт сохранённые host/port с дефолтами 127.0.0.1:4096.
    /// - Dependencies: `hostKey`, `portKey`.
    package static func serverBaseURL(defaults: UserDefaults = .standard) -> String {
        let host = defaults.string(forKey: hostKey).flatMap { $0.isEmpty ? nil : $0 } ?? "127.0.0.1"
        let port = defaults.object(forKey: portKey) as? Int ?? 4096
        return "http://\(host):\(port)"
    }
}

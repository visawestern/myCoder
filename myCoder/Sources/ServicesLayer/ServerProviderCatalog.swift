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

    package static func save(_ providers: [MimoProviderResponse], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(providers) else { return }
        defaults.set(data, forKey: storageKey)
    }

    package static func load(defaults: UserDefaults = .standard) -> [MimoProviderResponse] {
        guard let data = defaults.data(forKey: storageKey),
              let providers = try? JSONDecoder().decode([MimoProviderResponse].self, from: data) else {
            return []
        }
        return providers
    }

    package static func saveConnection(host: String, port: Int, defaults: UserDefaults = .standard) {
        defaults.set(host, forKey: hostKey)
        defaults.set(port, forKey: portKey)
    }

    package static func serverBaseURL(defaults: UserDefaults = .standard) -> String {
        let host = defaults.string(forKey: hostKey).flatMap { $0.isEmpty ? nil : $0 } ?? "127.0.0.1"
        let port = defaults.object(forKey: portKey) as? Int ?? 4096
        return "http://\(host):\(port)"
    }
}

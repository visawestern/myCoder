import Foundation

import MyCoderCore
import MyCoderStorage
/// One-time clean slate for provider state.
///
/// User directive: the app must start from scratch — no provider rows, no
/// API keys and no model selections carried over from an earlier project or
/// an earlier build. The wipe runs exactly once (guarded by a marker key) and
/// only touches provider state; chats, projects and UI preferences stay.
package enum ProviderCleanSlateReset {
    /// Marker written after the wipe so it never runs twice.
    package static let markerKey = "com.mycoder.providerCleanSlate.v1"

    /// Persisted provider state that must not survive the clean slate.
    package static let providerStateKeys: [String] = [
        // Server catalog + connection
        "com.mycoder.serverProviders",
        "com.mycoder.serverHost",
        "com.mycoder.serverPort",
        "com.mycoder.serverConnectionEnabled",
        // User-managed providers
        "com.mycoder.customProviders",
        "com.mycoder.localProviders",
        "com.mycoder.webProviders",
        // Per-provider switches
        "com.mycoder.disabledProviders",
        "com.mycoder.disabledModels",
        "com.mycoder.internalModels",
        "com.mycoder.modelCallParameters",
        "com.mycoder.modelMetadataOverrides",
        // Selections
        "com.mycoder.selectedModel",
        "com.mycoder.preferredModelID",
        "com.mycoder.selectedProviderID",
        "com.mycoder.preferredProviderID",
        "com.mycoder.selectedVariant",
        // Misc provider bookkeeping
        "com.mycoder.providersChanged",
        "com.mycoder.webRemoteChatMappings",
    ]

    /// Prefixes of dynamic keys that belong to provider state.
    package static let providerStatePrefixes: [String] = [
        "api_key_",
        "secret_",
        "encrypted_",
        "com.mycoder.toolResultFix.",
    ]

    /// Wipe once. Returns true when the wipe actually ran.
    @discardableResult
    /// - Input: `defaults` — UserDefaults
    /// - Output: Bool
    /// - What: Wipe once. Returns true when the wipe actually ran.
    /// - Dependencies: `UserDefaults`
    package static func runIfNeeded(defaults: UserDefaults = .standard) -> Bool {
        guard !defaults.bool(forKey: markerKey) else { return false }
        wipe(defaults: defaults)
        defaults.set(true, forKey: markerKey)
        return true
    }

    /// Remove every persisted provider artefact (rows, credentials, switches,
    /// selections). Idempotent.
    /// - Input: `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Remove every persisted provider artefact (rows, credentials, switches, selections). Idempotent.
    /// - Dependencies: `UserDefaults`
    package static func wipe(defaults: UserDefaults = .standard) {
        for key in providerStateKeys {
            defaults.removeObject(forKey: key)
        }
        let dynamicKeys = defaults.dictionaryRepresentation().keys.filter { key in
            providerStatePrefixes.contains { key.hasPrefix($0) }
        }
        for key in dynamicKeys {
            defaults.removeObject(forKey: key)
        }
    }

    /// Test hook: forget that the wipe already happened.
    /// - Input: `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Test hook: forget that the wipe already happened.
    /// - Dependencies: `UserDefaults`
    package static func resetMarker(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: markerKey)
    }
}

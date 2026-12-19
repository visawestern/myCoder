import Foundation

/// Explicit provider-preferences reset only. Reading a new or upgraded profile
/// must never be interpreted as consent to erase accounts, secrets or history.
package enum ProviderCleanSlateReset {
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

    /// Remove every persisted provider artefact (rows, credentials, switches,
    /// selections). Idempotent.
    /// - Input: `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Remove every persisted provider artefact (rows, credentials, switches, selections). Idempotent.
    /// - Dependencies: `UserDefaults`
    package static func wipe(defaults: UserDefaults) {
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
}

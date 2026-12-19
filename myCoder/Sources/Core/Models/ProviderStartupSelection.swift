import Foundation

/// Minimal, read-only launch input. The absence of old migration markers is
/// not a reset request. Reading never modifies stored providers or key data.
package struct ProviderStartupSelection {
    package let providerID: String
    package let modelID: String
    package let customCatalog: Data?

    /// - Input: defaults domain owned by the application or a test fixture.
    /// - Output: selected IDs and the unmodified custom-provider catalog.
    /// - What: restores saved launch inputs without migration, deletion, or probing.
    /// - Dependencies: Foundation UserDefaults.
    package static func read(defaults: UserDefaults) -> Self {
        Self(providerID: defaults.string(forKey: "com.mycoder.selectedProviderID") ?? "",
             modelID: defaults.string(forKey: "com.mycoder.selectedModel") ?? "",
             customCatalog: defaults.data(forKey: "com.mycoder.customProviders"))
    }
}

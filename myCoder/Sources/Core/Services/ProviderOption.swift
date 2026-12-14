import Foundation

/// A single row in the unified Providers list (server + custom + local).
/// Extracted to its own file so both ProviderSettingsLogic and
/// LocalProviderConfig can share it without a heavy dependency chain
/// (plan Раздел 1 Блок 1 п.6).
package struct ProviderOption: Equatable, Identifiable {
    package let id: String
    package let name: String
    package let isCustom: Bool
    package let isConnected: Bool

    package init(id: String, name: String, isCustom: Bool, isConnected: Bool) {
        self.id = id
        self.name = name
        self.isCustom = isCustom
        self.isConnected = isConnected
    }
}

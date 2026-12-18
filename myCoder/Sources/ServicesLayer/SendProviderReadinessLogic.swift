import Foundation

import MyCoderCore
import MyCoderStorage
package enum SendProviderReadinessLogic {
    package struct CustomProviderState: Equatable {
        package let id: String
        package let isEnabled: Bool
        package let requiresAPIKey: Bool
        package let hasAPIKey: Bool

        package init(id: String, isEnabled: Bool, requiresAPIKey: Bool, hasAPIKey: Bool) {
            self.id = id
            self.isEnabled = isEnabled
            self.requiresAPIKey = requiresAPIKey
            self.hasAPIKey = hasAPIKey
        }
    }

    /// - Input: состояние сервера, выбранный провайдер и списки кастомных/локальных/web id.
    /// - Output: текст ошибки подключения или nil.
    /// - What: проверяет, что выбранный провайдер доступен в одном из источников.
    /// - Dependencies: `CustomProviderState`.
    package static func connectionValidationError(
        serverConnected: Bool,
        selectedProviderID: String,
        customProviders: [CustomProviderState],
        localProviderIDs: [String],
        webProviderIDs: [String],
        serverProviderIDs: [String],
        webConnected: Bool?
    ) -> String? {
        let selected = selectedProviderID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty else {
            return genericProviderError
        }

        if let webID = webID(from: selected) {
            guard webProviderIDs.contains(webID) else { return genericProviderError }
            guard webConnected != false else {
                return "The selected web provider is not connected. Reconnect it in Settings before sending."
            }
            return nil
        }

        if localProviderIDs.contains(selected) { return nil }

        if !serverConnected && serverProviderIDs.contains(selected) {
            return "myCoder Serve is not running or disconnected. Start or reconnect myCoder Serve before sending."
        }

        if let custom = customProviders.first(where: { $0.id == selected && $0.isEnabled }) {
            if custom.requiresAPIKey && !custom.hasAPIKey {
                return "This provider requires an API key. Add it in Settings."
            }
            return nil
        }

        if serverConnected && (serverProviderIDs.isEmpty || serverProviderIDs.contains(selected)) {
            return nil
        }
        return genericProviderError
    }

    /// - Input: выбранная и фактическая модель.
    /// - Output: непустая фактическая, иначе trimmed-выбранная.
    /// - What: единый id модели для проверок отправки.
    /// - Dependencies: нет.
    package static func modelValidationID(selectedModel: String, effectiveModel: String) -> String {
        let effective = effectiveModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !effective.isEmpty { return effective }
        return selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// - Input: id провайдера.
    /// - Output: web-id без префикса `web:` или nil.
    /// - What: разбирает префикс и отбрасывает пустое.
    /// - Dependencies: нет.
    private static func webID(from providerID: String) -> String? {
        guard providerID.hasPrefix("web:") else { return nil }
        let value = String(providerID.dropFirst(4))
        return value.isEmpty ? nil : value
    }

    private static let genericProviderError =
        "No provider is ready. Connect the local agent, add a custom provider, configure a local model, or connect a web provider."
}

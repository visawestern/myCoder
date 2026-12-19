import Foundation

import MyCoderCore
import MyCoderStorage

/// A local configuration edit is not a provider failure: retrying or rotating
/// the already prepared chat would send it to an account the user did not pick.
package struct DirectRouteInvalidated: LocalizedError, Equatable, Sendable {
    package init() {}

    package var errorDescription: String? {
        "The API provider for this turn was changed or disabled. Select a provider and send again."
    }
}

package enum DirectRequestDispatch {
    package typealias Authorization = @MainActor @Sendable () throws -> Void

    /// - Input: captured route and the current provider catalog.
    /// - Output: none; throws if the provider no longer owns that endpoint.
    /// - What: matches by provider identity and the actual POST URL without
    ///   reading secrets, requiring a discovered model list or consulting the picker.
    /// - Dependencies: RetiredProviderSelection, LocalProviderConfig, CustomProvider.
    package static func validate(
        _ target: RotationTarget,
        custom: [CustomProvider],
        local: [LocalProviderConfig]
    ) throws {
        let id = target.providerID
        let locals = local.filter { $0.id == id }
        let customs = custom.filter { $0.id == id }
        guard !id.isEmpty, locals.count + customs.count == 1,
              !RetiredProviderSelection.matches(id, custom: custom, local: local) else {
            throw DirectRouteInvalidated()
        }
        let configured: String
        if let provider = locals.first {
            guard provider.isEnabled, provider.kind.supportsDirectAPI else {
                throw DirectRouteInvalidated()
            }
            configured = "\(provider.apiBaseURL)/v1"
        } else if let provider = customs.first, provider.isEnabled, provider.type.supportsDirectAPI,
                  !(provider.type == .acp && provider.acpEnabled) {
            configured = provider.baseURL
        } else {
            throw DirectRouteInvalidated()
        }
        guard !configured.isEmpty, completionURL(configured) == completionURL(target.baseURL) else {
            throw DirectRouteInvalidated()
        }
    }

    /// - Input: API base URL. - Output: URL string of this actual POST.
    /// - What: preserves path and only adds the separator when needed.
    /// - Dependencies: none.
    static func completionURL(_ baseURL: String) -> String {
        baseURL + (baseURL.hasSuffix("/") ? "" : "/") + "chat/completions"
    }

    /// - Input: optional app-owned validation. - Output: none; throws on Stop or an invalid route.
    /// - What: checks Stop both before and after reading current configuration on MainActor.
    /// - Dependencies: Task.checkCancellation, Authorization.
    static func check(_ authorization: Authorization?) async throws {
        guard let authorization else { return }
        try Task.checkCancellation()
        try await authorization()
        try Task.checkCancellation()
    }
}

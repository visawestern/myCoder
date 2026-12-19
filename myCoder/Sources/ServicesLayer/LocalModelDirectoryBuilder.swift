import Foundation

import MyCoderCore
import MyCoderStorage
/// Builds the local-model directory from configured providers.
/// Живёт в приложении: `LocalProviderConfig` — слой настроек (Services),
/// а сама директория/кандидаты — Core (модулизация, раунд 2).
package enum LocalModelDirectoryBuilder {
    /// Builds the directory from the configured local providers.
    ///
    /// Only supported local API providers can supply a context compiler.
    /// - Input: `localProviders` — настроенные локальные провайдеры.
    /// - Output: каталог кандидатов моделей.
    /// - What: берёт включённые OpenAI-совместимые провайдеры (STRATA) и их непустые модели.
    /// - Dependencies: `LocalProviderConfig`, `LocalModelCandidate`, `LocalModelDirectory`.
    package static func build(localProviders: [LocalProviderConfig]) -> LocalModelDirectory {
        var candidates: [LocalModelCandidate] = []
        for provider in localProviders where provider.isEnabled {
            guard provider.kind.supportsDirectAPI else { continue }
            let baseURL = "\(provider.apiBaseURL)/v1"
            let name = provider.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let providerName = (name?.isEmpty == false) ? name! : provider.kind.displayName
            for model in provider.models {
                let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                candidates.append(LocalModelCandidate(
                    providerID: provider.id,
                    providerName: providerName,
                    baseURL: baseURL,
                    apiKey: nil,
                    model: trimmed
                ))
            }
        }
        return LocalModelDirectory(candidates: candidates)
    }
}

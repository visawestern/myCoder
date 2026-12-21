import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProviderConnectionValidationLogic {
    /// - Input: `body` — JSON-ответ сервера.
    /// - Output: id моделей из ответа или [].
    /// - What: возвращает уникальные id из того же каталога, что даёт лимиты.
    /// - Dependencies: `ProviderModelCatalogEntry`.
    package static func modelIDs(from body: Data) -> [String] {
        let advertised = ProviderModelCatalogEntry.entries(from: body).filter(\.isAdvertised)
        return Set(advertised.map(\.id)).sorted()
    }

    /// - Input: HTTP-код и тело.
    /// - Output: true при 2xx и непустом списке моделей.
    /// - What: проверяет код и наличие моделей.
    /// - Dependencies: `modelIDs`.
    package static func isValidModelsResponse(statusCode: Int, body: Data) -> Bool {
        guard (200..<300).contains(statusCode) else { return false }
        return !modelIDs(from: body).isEmpty
    }

    /// - Input: optional HTTP status for the model-list request.
    /// - Output: a concise diagnostic containing no provider payload.
    /// - What: preserves real HTTP codes without displaying response contents.
    /// - Dependencies: none.
    package static func modelRefreshFailureMessage(statusCode: Int?) -> String {
        guard let statusCode else { return "Model request failed (no HTTP status)." }
        return "Model request failed (HTTP \(statusCode))."
    }
}

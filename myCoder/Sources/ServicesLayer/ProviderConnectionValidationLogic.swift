import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProviderConnectionValidationLogic {
    /// - Input: `body` — JSON-ответ сервера.
    /// - Output: id моделей из ответа или [].
    /// - What: разбирает JSON и собирает id моделей.
    /// - Dependencies: `JSONValue.parsedIfJSON`.
    package static func modelIDs(from body: Data) -> [String] {
        guard let json = JSONValue.parsedIfJSON(body) else { return [] }

        var ids: [String] = []
        for value in json["data"]?.arrayValue ?? [] {
            if let id = nonEmpty(value["id"]?.stringValue) {
                ids.append(id)
            }
        }

        for value in json["models"]?.arrayValue ?? [] {
            let id = nonEmpty(value["id"]?.stringValue)
            let name = nonEmpty(value["name"]?.stringValue)
            guard let raw = id ?? name else { continue }
            let normalized = raw.hasPrefix("models/")
                ? String(raw.dropFirst("models/".count))
                : raw
            if let model = nonEmpty(normalized) {
                ids.append(model)
            }
        }

        return Array(Set(ids)).sorted()
    }

    /// - Input: HTTP-код и тело.
    /// - Output: true при 2xx и непустом списке моделей.
    /// - What: проверяет код и наличие моделей.
    /// - Dependencies: `modelIDs`.
    package static func isValidModelsResponse(statusCode: Int, body: Data) -> Bool {
        guard (200..<300).contains(statusCode) else { return false }
        return !modelIDs(from: body).isEmpty
    }

    /// - Input: строка или nil.
    /// - Output: trimmed-строка или nil.
    /// - What: отбрасывает пустые.
    /// - Dependencies: нет.
    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

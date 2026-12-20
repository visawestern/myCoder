import Foundation

/// Разбор лимитов вывода из ответа `/models` (книга улучшений, п. 1.1).
///
/// Провайдеры отдают лимит по-разному: OpenAI-совместимые — `max_output_tokens`
/// или `top_provider.max_completion_tokens` (OpenRouter), некоторые — числом
/// в строке. Здесь один разбор для всех: модель → положительный лимит.
package enum ModelOutputLimitLogic {

    /// - Input: тело ответа `/models` (JSON).
    /// - Output: словарь «имя модели → лимит вывода в токенах».
    /// - What: применяет те же идентификаторы, что и обнаружение моделей;
    ///   валидный лимит прямого id выигрывает у альтернативной записи.
    /// - Dependencies: `ProviderModelCatalogEntry`, `limit(in:)`.
    package static func outputLimits(fromModelsResponse data: Data) -> [String: Int] {
        var result: [String: Int] = [:]
        for entry in ProviderModelCatalogEntry.entries(from: data) {
            guard let cap = limit(in: entry.fields) else { continue }
            result[entry.id] = cap
        }
        return result
    }

    /// - Input: одна запись модели из `/models`.
    /// - Output: положительный лимит вывода или nil.
    /// - What: ищет известные поля лимита сверху вниз, затем `top_provider`;
    ///   отрицательные и нулевые значения не считаются лимитом.
    /// - Dependencies: `positiveInt(_:)`.
    package static func limit(in entry: [String: JSONValue]) -> Int? {
        for key in ["max_output_tokens", "max_completion_tokens", "output_token_limit"] {
            if let value = positiveInt(entry[key]) { return value }
        }
        if let top = entry["top_provider"]?.objectValue {
            for key in ["max_completion_tokens", "max_output_tokens"] {
                if let value = positiveInt(top[key]) { return value }
            }
        }
        return nil
    }

    /// - Input: сырое значение из JSON (число, строка, bool, nil).
    /// - Output: положительное целое или nil.
    /// - What: bool не принимается за число, строка разбирается как Int.
    /// - Dependencies: `JSONValue`.
    private static func positiveInt(_ raw: JSONValue?) -> Int? {
        let value: Int?
        switch raw {
        case .number?: value = raw?.intValue
        case .string(let text)?: value = Int(text.trimmingCharacters(in: .whitespaces))
        default: value = nil
        }
        guard let value, value > 0 else { return nil }
        return value
    }
}

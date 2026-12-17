import Foundation

/// Разбор лимитов вывода из ответа `/models` (книга улучшений, п. 1.1).
///
/// Провайдеры отдают лимит по-разному: OpenAI-совместимые — `max_output_tokens`
/// или `top_provider.max_completion_tokens` (OpenRouter), некоторые — числом
/// в строке. Здесь один разбор для всех: модель → положительный лимит.
package enum ModelOutputLimitLogic {

    /// - Input: тело ответа `/models` (JSON).
    /// - Output: словарь «имя модели → лимит вывода в токенах».
    /// - What: читает `data` или `models`; понимает `id`/`name`, числа и
    ///   числовые строки, вложенный `top_provider`; битый ответ даёт пустой словарь.
    /// - Dependencies: `limit(in:)`.
    package static func outputLimits(fromModelsResponse data: Data) -> [String: Int] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        let entries = (root["data"] as? [[String: Any]])
            ?? (root["models"] as? [[String: Any]])
            ?? []
        var result: [String: Int] = [:]
        for entry in entries {
            guard let rawName = (entry["id"] as? String) ?? (entry["name"] as? String),
                  !rawName.isEmpty else { continue }
            let name = rawName.hasPrefix("models/") ? String(rawName.dropFirst("models/".count)) : rawName
            guard let limit = limit(in: entry), limit > 0 else { continue }
            result[name] = limit
        }
        return result
    }

    /// - Input: одна запись модели из `/models`.
    /// - Output: положительный лимит вывода или nil.
    /// - What: ищет известные поля лимита сверху вниз, затем `top_provider`;
    ///   отрицательные и нулевые значения не считаются лимитом.
    /// - Dependencies: `positiveInt(_:)`.
    package static func limit(in entry: [String: Any]) -> Int? {
        for key in ["max_output_tokens", "max_completion_tokens", "output_token_limit"] {
            if let value = positiveInt(entry[key]) { return value }
        }
        if let top = entry["top_provider"] as? [String: Any] {
            for key in ["max_completion_tokens", "max_output_tokens"] {
                if let value = positiveInt(top[key]) { return value }
            }
        }
        return nil
    }

    /// - Input: сырое значение из JSON (число, строка, bool, nil).
    /// - Output: положительное целое или nil.
    /// - What: bool не принимается за число, строка разбирается как Int.
    /// - Dependencies: `CFGetTypeID`.
    private static func positiveInt(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let value = number.intValue
            return value > 0 ? value : nil
        }
        if let value = raw as? Int { return value > 0 ? value : nil }
        if let text = raw as? String, let value = Int(text.trimmingCharacters(in: .whitespaces)) {
            return value > 0 ? value : nil
        }
        return nil
    }
}

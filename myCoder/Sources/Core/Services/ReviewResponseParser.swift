import Foundation

/// Minimal JSON contract for an independent review result.
package enum ReviewResponseParser {
    private struct Payload: Decodable {
        package let issues: [String]?
        package let complete: Bool?
    }

    /// Extracts concrete issues; malformed output is never treated as clean.
    ///
    /// Вход: текст ответа ревью-модели.
    /// Выход: массив проблем; невалидный JSON даёт одну ошибку парсинга.
    /// Зависимости: `JSONDecoder`.
    /// - Input: `text` — String
    /// - Output: [String]
    /// - What: Extracts concrete issues; malformed output is never treated as clean.
    /// - Dependencies: `JSONDecoder`, `Payload.self`, `Review`, `JSON`
    package static func issues(from text: String) -> [String] {
        guard let data = firstJSONObject(in: text)?.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? ["Review response is empty"] : ["Review response is not valid JSON: \(trimmed.prefix(200))"]
        }
        if let issues = payload.issues { return issues.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
        return payload.complete == true ? [] : ["Review did not confirm completion"]
    }

    /// Stable findings block sent to the correction role.
    /// - Input: `issues` — [String]
    /// - Output: String
    /// - What: Stable findings block sent to the correction role.
    /// - Dependencies: нет
    package static func findingsText(_ issues: [String]) -> String {
        issues.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
    }

    /// - Input: `text`.
    /// - Output: первый сбалансированный JSON-объект или nil.
    /// - What: ищет первую `{` и считает глубину скобок.
    /// - Dependencies: нет.
    private static func firstJSONObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        for (offset, character) in text[start...].enumerated() {
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 {
                    let end = text.index(start, offsetBy: offset)
                    return String(text[start...end])
                }
            }
        }
        return nil
    }
}

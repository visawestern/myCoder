import Foundation
import MyCoderCore

/// Query tokenization and ranking for `code_search`. Kept separate from the
/// store so the ranking can be tested without a database.
package enum CodeIndexQuery {

    package static let stopWords: Set<String> = [
        "the", "and", "for", "with", "this", "that", "where", "what", "how",
        "как", "что", "где", "для", "или", "это", "все", "мне", "надо", "нужно"
    ]

    /// - Input: текст запроса.
    /// - Output: уникальные слова в нижнем регистре, без стоп-слов и короче двух символов.
    /// - What: разбивает по небуквенным символам, `_` оставляет в слове.
    /// - Dependencies: `append(_:to:seen:)`.
    package static func terms(_ query: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        var current = ""
        for scalar in query.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                append(current, to: &result, seen: &seen)
                current = ""
            }
        }
        append(current, to: &result, seen: &seen)
        return result
    }

    /// - Input: слово, накопленный список и множество уже виденных.
    /// - Output: нет; дописывает слово в `result`.
    /// - What: отбрасывает короткие слова, стоп-слова и повторы.
    /// - Dependencies: `stopWords`.
    private static func append(_ value: String, to result: inout [String], seen: inout Set<String>) {
        guard value.count >= 2, !stopWords.contains(value), seen.insert(value).inserted else { return }
        result.append(value)
    }

    /// Exact name > name prefix > name contains > path contains. Matched terms
    /// add up, so a query covering both a symbol and its file wins.
    /// - Input: символ и слова запроса.
    /// - Output: оценка: имя совпало 8, префикс 5, содержит 3, путь 1, по каждому слову.
    /// - What: ранжирование `code_search`.
    /// - Dependencies: нет.
    package static func score(_ symbol: CodeSymbol, terms: [String]) -> Int {
        let name = symbol.name.lowercased()
        let path = symbol.path.lowercased()
        var score = 0
        for term in terms {
            if name == term { score += 8 }
            else if name.hasPrefix(term) { score += 5 }
            else if name.contains(term) { score += 3 }
            else if path.contains(term) { score += 1 }
        }
        switch symbol.kind {
        case "type": score += 2
        case "func": score += 1
        default: break
        }
        return score
    }
}

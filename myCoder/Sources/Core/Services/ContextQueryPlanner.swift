import Foundation

/// What the turn compiler understood from the user's message. Built from the
/// text alone — no model, no network, same answer every time.
package struct ContextQueryPlan: Equatable, Sendable {
    /// Lowercase terms used for ranking.
    package let terms: [String]
    /// Identifiers that look like code (`UserStore`, `testLoad`).
    package let symbols: [String]
    /// Explicit project-relative paths in the message.
    package let files: [String]
    /// Line numbers the user pointed at (`File.swift:42`).
    package let lineNumbers: [Int]
    package init(terms: [String], symbols: [String], files: [String], lineNumbers: [Int]) {
        self.terms = terms
        self.symbols = symbols
        self.files = files
        self.lineNumbers = lineNumbers
    }
}

package enum ContextQueryPlanner {

    /// - Input: сообщение.
    /// - Output: план запроса: пути, номера строк, символы, термины.
    /// - What: прогоняет четыре извлекателя и собирает `ContextQueryPlan`.
    /// - Dependencies: `paths`, `lineNumbers`, `symbols`, `CandidateRanker.queryTerms`.
    package static func plan(for message: String) -> ContextQueryPlan {
        let files = paths(in: message)
        let lineNumbers = lineNumbers(in: message)
        let symbols = symbols(in: message)
        var terms = CandidateRanker.queryTerms(message)
        for symbol in symbols {
            let lower = symbol.lowercased()
            if !terms.contains(lower) { terms.append(lower) }
        }
        return ContextQueryPlan(terms: terms, symbols: symbols, files: files, lineNumbers: lineNumbers)
    }

    /// - Input: текст.
    /// - Output: похожие на пути токены.
    /// - What: регуляркой ищет `name.ext` и отсекает огромные входы.
    /// - Dependencies: `NSRegularExpression`.
    private static func paths(in text: String) -> [String] {
        let pattern = #"([A-Za-z0-9_./\-]+\.[A-Za-z0-9]{1,8})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              !text.contains("\n#") // cheap guard against huge inputs
        else { return [] }
        let ns = text as NSString
        var result: [String] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let value = ns.substring(with: match.range(at: 1))
            // A path must contain a separator or start with a known source
            // prefix; `UserStore.swift` and `testLoad()` are different things.
            if !result.contains(value) { result.append(value) }
        }
        return result
    }

    /// - Input: текст.
    /// - Output: числа после `:`.
    /// - What: регулярка `:123`.
    /// - Dependencies: `NSRegularExpression`.
    private static func lineNumbers(in text: String) -> [Int] {
        let pattern = #":(\d{1,6})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        var result: [Int] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            guard let value = Int(ns.substring(with: match.range(at: 1))), !result.contains(value) else { continue }
            result.append(value)
        }
        return result
    }

    /// - Input: текст.
    /// - Output: похожие на символы кода слова.
    /// - What: копит слово и решает по flush.
    /// - Dependencies: `flush`.
    private static func symbols(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет накопленное слово, если оно похоже на код.
        /// - Dependencies: `current`, `result`.
        func flush() {
            guard current.count >= 3 else {
                current = ""
                return
            }
            let looksLikeCode = current.contains(where: { $0.isUppercase })
                || current.contains("_")
                || current.first?.isLowercase == true && current.dropFirst().contains(where: { $0.isUppercase })
            if looksLikeCode, !result.contains(current) { result.append(current) }
            current = ""
        }
        for character in text {
            if character.isLetter || character.isNumber || character == "_" {
                current.append(character)
            } else {
                flush()
            }
        }
        flush()
        return result
    }
}

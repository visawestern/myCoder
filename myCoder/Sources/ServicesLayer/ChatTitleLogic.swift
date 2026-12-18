import Foundation

import MyCoderCore
import MyCoderStorage
/// Chat titles derived from the request text (no model call: instant,
/// offline, zero tokens). A local generative model may refine these later;
/// this heuristic is the floor that always produces a distinct, readable row.
package enum ChatTitleLogic {
    /// Maximum title length including any dedup suffix.
    package static let maxLength = 60
    /// Words taken from the head of the request.
    package static let maxWords = 8

    /// Title for `text`, unique against `existingTitles` ("New Chat" fallback).
    /// - Input: `text` — String, `existingTitles` — [String]
    /// - Output: String
    /// - What: Title for `text`, unique against `existingTitles` ("New Chat" fallback).
    /// - Dependencies: `New`, `Chat`
    package static func title(for text: String, existingTitles: [String] = []) -> String {
        let words = tokenize(text).prefix(maxWords)
        guard !words.isEmpty else { return "New Chat" }
        var base = words.joined(separator: " ")
        if base.count > maxLength {
            base = String(base.prefix(maxLength))
            if let lastSpace = base.lastIndex(of: " ") {
                base = String(base[..<lastSpace])
            }
        }
        if !existingTitles.contains(base) { return base }
        // Номер идёт ПЕРЕД именем, а не после: в списке чатов рядом стоящие
        // «New chat 2 / New chat 3» неразличимы, а «2. New chat» читается
        // сразу (owner directive 2026-12-03).
        var n = 2
        while existingTitles.contains("\(n). \(base)") { n += 1 }
        var prefixed = "\(n). \(base)"
        if prefixed.count > maxLength + 4 {
            prefixed = "\(n). " + String(base.prefix(maxLength))
        }
        return prefixed
    }

    /// Lowercased? No — keep the user's casing. Split on whitespace,
    /// drop empties, strip leading command punctuation from the first token.
    /// - Input: `text` — строка пользователя.
    /// - Output: токены без пустых, с очищенной пунктуацией в начале первого.
    /// - What: режет по пробелам и снимает `!/?@#$` с первого токена, сохраняя регистр.
    /// - Dependencies: Foundation (`components(separatedBy:)`, фильтрация).
    package static func tokenize(_ text: String) -> [String] {
        var tokens = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        guard var first = tokens.first else { return [] }
        while let c = first.first, "!/?@#$".contains(c) {
            first.removeFirst()
        }
        if first.isEmpty {
            tokens.removeFirst()
        } else {
            tokens[0] = first
        }
        return tokens
    }
}

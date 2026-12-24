import AppKit
import SwiftUI

import MyCoderCore
import MyCoderStorage
/// One classified run of source code.
package struct CodeToken: Equatable {
    package let text: String
    package let kind: CodeTokenKind

    package init(text: String, kind: CodeTokenKind) {
        self.text = text
        self.kind = kind
    }
}

/// Language-aware tokenizer used by the chat code spoiler and by the
/// markdown renderer. It is intentionally a lexer, not a compiler: it
/// recognises comments, strings, numbers, keywords, declarations and calls
/// well enough to colour code the way the configured theme promises, while
/// never altering the source text (`tokens.map(\.text).joined() == code`).
package enum CodeSyntaxHighlighter {

    // MARK: - Public API

    /// True for explicit diff/patch blocks and for any block whose lines carry
    /// unified-diff markers — same rule the old SwiftUI renderer used.
    /// - Input: `code` — String, `language` — String
    /// - Output: Bool
    /// - What: True for explicit diff/patch blocks and for any block whose lines carry unified-diff markers — same rule the old SwiftUI renderer used.
    /// - Dependencies: нет
    package static func isDiff(code: String, language: String) -> Bool {
        let lower = language.lowercased()
        if lower == "diff" || lower == "patch" { return true }
        return code.components(separatedBy: "\n").contains { line in
            line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@")
                || line.hasPrefix("diff --git") || line.hasPrefix("index ")
        }
    }

    /// - Input: код и язык.
    /// - Output: токены подсветки.
    /// - What: diff-режим отдельно, иначе лексический разбор по профилю языка.
    /// - Dependencies: `isDiff`, `diffTokens`, `SyntaxProfile`.
    package static func tokenize(_ code: String, language: String) -> [CodeToken] {
        guard !code.isEmpty else { return [] }
        if isDiff(code: code, language: language) {
            return diffTokens(code)
        }

        let profile = SyntaxProfile(language: language)
        let chars = Array(code)
        // A cold lexer probes these markers at many source positions. Convert
        // each constant to Characters once, not anew at every probe.
        let lineComments = profile.lineComments.map { Array($0) }
        let blockStart: [Character] = ["/", "*"]
        let blockEnd: [Character] = ["*", "/"]
        let htmlStart: [Character] = ["<", "!", "-", "-"]
        let htmlEnd: [Character] = ["-", "-", ">"]
        var tokens: [CodeToken] = []
        var plain = ""
        var index = 0
        var pendingDeclaration: CodeTokenKind?

        /// - Input: нет.
        /// - Output: нет.
        /// - What: сбрасывает накопленный plain-текст в токен.
        /// - Dependencies: `plain`, `tokens`.
        func flushPlain() {
            guard !plain.isEmpty else { return }
            tokens.append(CodeToken(text: plain, kind: .text))
            plain = ""
        }

        /// - Input: текст и вид токена.
        /// - Output: нет.
        /// - What: сначала сбрасывает plain, затем добавляет токен.
        /// - Dependencies: `flushPlain`, `tokens`.
        func emit(_ text: String, _ kind: CodeTokenKind) {
            flushPlain()
            tokens.append(CodeToken(text: text, kind: kind))
        }

        /// - Input: маркер и позиция.
        /// - Output: true, если маркер начинается здесь.
        /// - What: посимвольное сравнение в пределах текста.
        /// - Dependencies: `chars`.
        func starts(with marker: [Character], at position: Int) -> Bool {
            guard position + marker.count <= chars.count else { return false }
            for offset in 0..<marker.count where chars[position + offset] != marker[offset] {
                return false
            }
            return true
        }

        /// - Input: старт и кавычка.
        /// - Output: индекс после конца строки.
        /// - What: учитывает тройные кавычки профиля и экранирование.
        /// - Dependencies: `profile`, `chars`.
        func consumeString(from start: Int, quote: Character) -> Int {
            let triple = profile.tripleQuotes
                && start + 2 < chars.count
                && chars[start] == quote
                && chars[start + 1] == quote
                && chars[start + 2] == quote
            var cursor = start + (triple ? 3 : 1)
            while cursor < chars.count {
                let character = chars[cursor]
                if profile.escapesStrings && character == "\\" {
                    cursor = min(cursor + 2, chars.count)
                    continue
                }
                if triple {
                    if character == quote,
                       cursor + 2 < chars.count,
                       chars[cursor + 1] == quote,
                       chars[cursor + 2] == quote {
                        return cursor + 3
                    }
                } else {
                    if character == quote { return cursor + 1 }
                    if character == "\n" { return cursor }
                }
                cursor += 1
            }
            return chars.count
        }

        /// - Input: готовый маркер и старт.
        /// - Output: позиция первого вхождения или nil.
        /// - What: линейный поиск без повторного преобразования маркера.
        /// - Dependencies: `starts`, `chars`.
        func consumeUntil(_ marker: [Character], from start: Int) -> Int? {
            var cursor = start
            while cursor < chars.count {
                if starts(with: marker, at: cursor) {
                    return cursor
                }
                cursor += 1
            }
            return nil
        }

        while index < chars.count {
            let character = chars[index]

            // Comments ------------------------------------------------------
            if let marker = lineComments.first(where: { starts(with: $0, at: index) }) {
                let start = index
                index += marker.count
                while index < chars.count && chars[index] != "\n" { index += 1 }
                emit(String(chars[start..<index]), .comment)
                continue
            }

            if profile.blockComment, starts(with: blockStart, at: index) {
                let start = index
                if let end = consumeUntil(blockEnd, from: index + 2) {
                    index = min(end + 2, chars.count)
                } else {
                    index = chars.count
                }
                emit(String(chars[start..<index]), .comment)
                continue
            }

            if profile.htmlComment, starts(with: htmlStart, at: index) {
                let start = index
                if let end = consumeUntil(htmlEnd, from: index + 4) {
                    index = min(end + 3, chars.count)
                } else {
                    index = chars.count
                }
                emit(String(chars[start..<index]), .comment)
                continue
            }

            // Strings -------------------------------------------------------
            let isRawPrefix = profile.stringPrefixes.contains(character)
                && index + 1 < chars.count
                && profile.quotes.contains(chars[index + 1])
            if profile.quotes.contains(character) || isRawPrefix {
                let start = index
                var cursor = index
                if isRawPrefix { cursor += 1 }
                index = consumeString(from: cursor, quote: chars[cursor])
                emit(String(chars[start..<index]), .string)
                continue
            }

            // Decorators / attributes --------------------------------------
            if character == "@", profile.decorators, index + 1 < chars.count,
               isIdentifierStart(chars[index + 1]) {
                let start = index
                index += 1
                while index < chars.count && isIdentifierBody(chars[index]) { index += 1 }
                while index + 1 < chars.count && chars[index] == "." && isIdentifierStart(chars[index + 1]) {
                    index += 1
                    while index < chars.count && isIdentifierBody(chars[index]) { index += 1 }
                }
                emit(String(chars[start..<index]), .decorator)
                continue
            }

            // Numbers -------------------------------------------------------
            if character.isNumber {
                let start = index
                while index < chars.count {
                    let next = chars[index]
                    if next.isLetter || next.isNumber || next == "." || next == "_" {
                        index += 1
                    } else if (next == "+" || next == "-"),
                              index > start,
                              chars[index - 1] == "e" || chars[index - 1] == "E" {
                        index += 1
                    } else {
                        break
                    }
                }
                emit(String(chars[start..<index]), .number)
                continue
            }

            // Identifiers ---------------------------------------------------
            if isIdentifierStart(character) {
                let start = index
                while index < chars.count && isIdentifierBody(chars[index]) { index += 1 }
                let word = String(chars[start..<index])
                let normalized = profile.caseInsensitiveKeywords ? word.lowercased() : word

                if let declaration = pendingDeclaration {
                    pendingDeclaration = nil
                    emit(word, declaration)
                    continue
                }

                if profile.keywords.contains(normalized) {
                    if let declaration = profile.declarations[normalized] {
                        pendingDeclaration = declaration
                    }
                    emit(word, .keyword)
                    continue
                }

                if profile.constants.contains(normalized.lowercased()) {
                    emit(word, .constant)
                    continue
                }

                if profile.builtins.contains(normalized)
                    || profile.builtins.contains(normalized.lowercased()) {
                    emit(word, .function)
                    continue
                }

                var cursor = index
                while cursor < chars.count && chars[cursor].isWhitespace { cursor += 1 }
                if cursor < chars.count && chars[cursor] == "(" {
                    emit(word, .function)
                    continue
                }

                if let first = word.first, first.isUppercase {
                    emit(word, .type)
                    continue
                }

                plain += word
                continue
            }

            plain.append(character)
            index += 1
        }

        flushPlain()
        return tokens
    }

    /// - Input: код, язык, палитра.
    /// - Output: подсвеченная строка SwiftUI.
    /// - What: токенизирует и красит каждый токен.
    /// - Dependencies: `tokenize`, `CodePalette`.
    package static func attributed(_ code: String, language: String, palette: CodePalette) -> AttributedString {
        var result = AttributedString()
        for token in tokenize(code, language: language) {
            var piece = AttributedString(token.text)
            piece.foregroundColor = palette.color(for: token.kind)
            result.append(piece)
        }
        return result
    }

    /// - Input: код, язык, палитра, размер шрифта.
    /// - Output: подсвеченная строка AppKit.
    /// - What: токенизирует и красит с моноширинным шрифтом.
    /// - Dependencies: `tokenize`, `CodePalette`, `NSAttributedString`.
    package static func nsAttributed(
        _ code: String,
        language: String,
        palette: CodePalette,
        fontSize: CGFloat
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        for token in tokenize(code, language: language) {
            result.append(NSAttributedString(string: token.text, attributes: [
                .font: font,
                .foregroundColor: NSColor(palette.color(for: token.kind))
            ]))
        }
        return result
    }

    // MARK: - Diff

    /// - Input: diff-текст.
    /// - Output: токены с видами добавления/удаления.
    /// - What: построчно раскрашивает `+`/`-`.
    /// - Dependencies: `CodeToken`.
    private static func diffTokens(_ code: String) -> [CodeToken] {
        let lines = code.components(separatedBy: "\n")
        var tokens: [CodeToken] = []
        for (index, line) in lines.enumerated() {
            if index > 0 {
                tokens.append(CodeToken(text: "\n", kind: .text))
            }
            let kind: CodeTokenKind
            if line.hasPrefix("@@") || line.hasPrefix("diff --git") || line.hasPrefix("index ")
                || line.hasPrefix("+++") || line.hasPrefix("---") {
                kind = .diffMeta
            } else if line.hasPrefix("+") {
                kind = .diffAdded
            } else if line.hasPrefix("-") {
                kind = .diffRemoved
            } else {
                kind = .text
            }
            tokens.append(CodeToken(text: line, kind: kind))
        }
        return tokens
    }

    // MARK: - Character helpers

    /// - Input: символ.
    /// - Output: true для буквы, `_` или `$`.
    /// - What: начало идентификатора.
    /// - Dependencies: нет.
    private static func isIdentifierStart(_ character: Character) -> Bool {
        character.isLetter || character == "_" || character == "$"
    }

    /// - Input: символ.
    /// - Output: true для буквы, цифры, `_` или `$`.
    /// - What: продолжение идентификатора.
    /// - Dependencies: нет.
    private static func isIdentifierBody(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "$"
    }
}

// MARK: - Language profiles

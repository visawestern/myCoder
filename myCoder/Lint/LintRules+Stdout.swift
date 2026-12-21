import Foundation

extension LintRules {
    /// - Input: a production Swift file and its original text.
    /// - Output: violations at direct print and Swift.print call sites.
    /// - What: preserves CLI stdout outside myCoder/Sources and leaves unrelated
    ///   member calls alone; this is a spelling check, not name resolution.
    /// - Dependencies: SwiftLintSourceScanner.
    static func appStdoutCalls(path: String, source: String) -> [LintViolation] {
        guard path.hasPrefix("myCoder/Sources/"), source.contains("print") else { return [] }
        var scanner = SwiftLintSourceScanner(source)
        return scanner.callLines().map { line in
            LintViolation(rule: "app-stdout-print", path: path, line: line,
                          message: "direct print bypasses the app log; use AppLog or the appropriate diagnostic channel")
        }
    }
}

/// A compact shared scanner for direct stdout and optional-try spellings.
/// Literal text and comments are not code; interpolation expressions remain code.
struct SwiftLintSourceScanner {
    private enum Kind: Equatable { case print, swift, funcKeyword, dot, openParen, expressionStart, other }
    private struct Token {
        let kind: Kind
        let line: Int
    }
    private enum Context {
        case code(interpolationDepth: Int?)
        case string(hashes: Int, quotes: Int)
    }

    private let source: [Character]
    private var index = 0
    private var line = 1
    private var tokens: [Token] = []
    private var optionalTryLines: [Int] = []
    private var explainedTryLines: Set<Int> = []
    private var contexts: [Context] = [.code(interpolationDepth: nil)]

    init(_ source: String) {
        self.source = Array(source)
    }

    /// - Input: scanner initialized with source.
    /// - Output: one line number per direct call; member names/declarations are excluded.
    /// - What: recognizes token sequences regardless of intervening whitespace/comments.
    /// - Dependencies: scanCode, scanString.
    mutating func callLines() -> [Int] {
        scan()
        return tokens.indices.compactMap { i in
            guard tokens[i].kind == .print, i + 1 < tokens.count,
                  tokens[i + 1].kind == .openParen else { return nil }
            if i > 0, tokens[i - 1].kind == .funcKeyword { return nil }
            if i > 0, tokens[i - 1].kind == .dot {
                guard i > 1, tokens[i - 2].kind == .swift else { return nil }
                if i > 2, tokens[i - 3].kind == .dot { return nil }
            }
            return tokens[i].line
        }
    }

    /// - Input: scanner initialized with source.
    /// - Output: one line per optional try without an actual, nonempty line-comment explanation.
    /// - What: keeps unrelated literal text and comments out of the check.
    /// - Dependencies: scan, scanWord, scanLineComment.
    mutating func unexplainedOptionalTryLines() -> [Int] {
        scan()
        return optionalTryLines.filter { !explainedTryLines.contains($0) }
    }

    /// - Input: source and scanner cursor.
    /// - Output: tokens, optional tries and their explanations in source order.
    /// - What: traverses every context once, including string interpolations.
    /// - Dependencies: scanCode, scanString.
    private mutating func scan() {
        while index < source.count {
            switch contexts[contexts.count - 1] {
            case .code(let depth): scanCode(interpolationDepth: depth)
            case .string(let hashes, let quotes): scanString(hashes: hashes, quotes: quotes)
            }
        }
    }

    /// - Input: nesting depth when reading a string interpolation, otherwise nil.
    /// - Output: advances through one code token or ignored segment.
    /// - What: masks comments and literal text without changing line diagnostics.
    /// - Dependencies: matching, skipBlockComment, scanWord, regexEnd.
    private mutating func scanCode(interpolationDepth: Int?) {
        let char = source[index]
        if char.isWhitespace { advance(to: index + 1); return }
        if matching("/", count: 2, at: index) {
            scanLineComment()
            return
        }
        if char == "/", matching("*", count: 1, at: index + 1) {
            skipBlockComment()
            return
        }
        var opener = index
        while matching("#", count: 1, at: opener) { opener += 1 }
        let hashes = opener - index
        if matching("\"", count: 1, at: opener) {
            let quotes = matching("\"", count: 3, at: opener) ? 3 : 1
            emit(.other)
            contexts.append(.string(hashes: hashes, quotes: quotes))
            advance(to: opener + quotes)
            return
        }
        let previousCanStartRegex = tokens.last.map { $0.kind == .expressionStart || $0.kind == .openParen } ?? true
        let bareRegex = hashes == 0 && previousCanStartRegex && opener + 1 < source.count
            && !source[opener + 1].isWhitespace
        if (hashes > 0 || bareRegex), matching("/", count: 1, at: opener),
           let end = regexEnd(after: opener, hashes: hashes) {
            emit(.other)
            advance(to: end)
            return
        }
        scanToken(char, interpolationDepth: interpolationDepth)
    }

    /// - Input: first significant nonliteral code character and optional interpolation depth.
    /// - Output: advances through the token and updates interpolation nesting.
    /// - What: distinguishes identifiers, member access, arguments and token barriers.
    /// - Dependencies: scanWord, emit, advance.
    private mutating func scanToken(_ char: Character, interpolationDepth: Int?) {
        if char == "\u{60}" || Self.isWord(char) {
            scanWord(escaped: char == "\u{60}")
            return
        }
        switch char {
        case ".": emit(.dot)
        case "(":
            emit(.openParen)
            if let depth = interpolationDepth { contexts[contexts.count - 1] = .code(interpolationDepth: depth + 1) }
        case ")":
            emit(.other)
            if let depth = interpolationDepth {
                if depth == 1 { contexts.removeLast() }
                else { contexts[contexts.count - 1] = .code(interpolationDepth: depth - 1) }
            }
        case "=", "[", "{", ",", ":", ";", "?", "!": emit(.expressionStart)
        default: emit(.other)
        }
        advance(to: index + 1)
    }

    /// - Input: plain or backtick-escaped identifier at the cursor.
    /// - Output: classifies the whole token, never a substring of another name.
    /// - What: recognizes the print rules and expression-leading keywords without semantic lookup.
    /// - Dependencies: isWord, emit, advance.
    private mutating func scanWord(escaped: Bool) {
        let start = index + (escaped ? 1 : 0)
        var end = start
        while end < source.count, Self.isWord(source[end]) { end += 1 }
        let word = String(source[start..<end])
        if !escaped, word == "try", matching("?", count: 1, at: end), tokens.last?.kind != .dot {
            optionalTryLines.append(line)
        }
        switch word {
        case "print": emit(.print)
        case "Swift": emit(.swift)
        case "func" where !escaped: emit(.funcKeyword)
        case "return", "throw", "case", "yield", "try", "await", "in", "where": emit(.expressionStart)
        default: emit(.other)
        }
        advance(to: end + (escaped && matching("\u{60}", count: 1, at: end) ? 1 : 0))
    }

    /// - Input: exact string-literal hash and quote delimiter widths.
    /// - Output: advances, possibly pushing executable interpolated code.
    /// - What: raw hashes must match escapes and terminators; literal text never emits tokens.
    /// - Dependencies: matching, advance.
    private mutating func scanString(hashes: Int, quotes: Int) {
        let char = source[index]
        if char == "\\", matching("#", count: hashes, at: index + 1) {
            let escaped = index + 1 + hashes
            if matching("(", count: 1, at: escaped) {
                emit(.expressionStart)
                contexts.append(.code(interpolationDepth: 1))
            }
            advance(to: min(source.count, escaped + 1))
        } else if matching("\"", count: quotes, at: index),
                  matching("#", count: hashes, at: index + quotes) {
            contexts.removeLast()
            emit(.other)
            advance(to: index + quotes + hashes)
        } else {
            advance(to: index + 1)
        }
    }

    /// - Input: cursor on the opening slashes of a real line comment.
    /// - Output: advances to the next newline; records an explanation only when nonempty.
    /// - What: a marker in a string, block comment or after another comment prefix cannot waive a try.
    /// - Dependencies: explainedTryLines.
    private mutating func scanLineComment() {
        let start = index + 2
        index = start
        while index < source.count, !source[index].isNewline { index += 1 }
        let text = String(source[start..<index]).trimmingCharacters(in: .whitespaces)
        let marker = "best-effort:"
        if text.hasPrefix(marker),
           !text.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).isEmpty {
            explainedTryLines.insert(line)
        }
    }

    /// - Input: cursor on the start of a Swift block comment.
    /// - Output: advances past its closing boundary.
    /// - What: handles nested block comments and resumes code on the same line.
    /// - Dependencies: matching, advance.
    private mutating func skipBlockComment() {
        var depth = 1
        advance(to: index + 2)
        while index < source.count, depth > 0 {
            if source[index] == "/", matching("*", count: 1, at: index + 1) {
                depth += 1
                advance(to: index + 2)
            } else if source[index] == "*", matching("/", count: 1, at: index + 1) {
                depth -= 1
                advance(to: index + 2)
            } else {
                advance(to: index + 1)
            }
        }
    }

    /// - Input: slash of a candidate regex and its delimiter hash count.
    /// - Output: next position if a matching closing delimiter exists.
    /// - What: masks explicit extended regexes and bare regexes in expression-start positions,
    ///   without treating a normal division following a value as a regex.
    /// - Dependencies: matching.
    private func regexEnd(after opener: Int, hashes: Int) -> Int? {
        var i = opener + 1
        var inClass = false
        while i < source.count {
            let char = source[i]
            if char.isNewline, hashes == 0 { return nil }
            if char == "\\" { i += 2; continue }
            if char == "[" { inClass = true }
            if char == "]" { inClass = false }
            if char == "/", !inClass, matching("#", count: hashes, at: i + 1) {
                return i + 1 + hashes
            }
            i += 1
        }
        return nil
    }

    /// - Input: single source character.
    /// - Output: true for identifier pieces, conservatively including Unicode.
    /// - What: prevents matching suffixes in other names.
    /// - Dependencies: Character.
    private static func isWord(_ char: Character) -> Bool {
        char.isLetter || char.isNumber || char == "_" || char == "$"
            || char.unicodeScalars.contains { $0.value > 127 && !$0.properties.isWhitespace }
    }

    /// - Input: repeated delimiter and index where it should begin.
    /// - Output: whether that complete delimiter is present.
    /// - What: checks comment/literal boundaries without reading outside source.
    /// - Dependencies: source.
    private func matching(_ char: Character, count: Int, at start: Int) -> Bool {
        start + count <= source.count && source[start..<(start + count)].allSatisfy { $0 == char }
    }

    /// - Input: destination cursor.
    /// - Output: updates position and counts newlines traversed.
    /// - What: keeps line numbers stable even inside multiline text.
    /// - Dependencies: source.
    private mutating func advance(to end: Int) {
        while index < end {
            // Git hunk coordinates split only at LF (including CRLF).
            if source[index] == "\n" || source[index] == "\r\n" { line += 1 }
            index += 1
        }
    }

    /// - Input: significant token classification.
    /// - Output: token at the current source line.
    /// - What: comments/whitespace do not insert token boundaries.
    /// - Dependencies: Token.
    private mutating func emit(_ kind: Kind) {
        tokens.append(Token(kind: kind, line: line))
    }
}

import Foundation

/// One declared symbol found in a source file.
package enum SymbolNameExtractor {

    // MARK: - Public API

    /// - Input: текст и язык.
    /// - Output: объявления символов.
    /// - What: берёт правила языка, маскирует текст и находит блоки.
    /// - Dependencies: `rules(for:)`, `mask`, `SymbolDeclaration`.
    package static func declarations(in text: String, language: String) -> [SymbolDeclaration] {
        let rules = rules(for: language)
        guard !rules.isEmpty, !text.isEmpty else { return [] }
        let masked = mask(text, language: language)
        let lines = LineIndex(text: masked)
        let ns = masked as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var found: [SymbolDeclaration] = []
        var seen = Set<String>()
        for rule in rules {
            for match in rule.regex.matches(in: masked, options: [], range: fullRange) {
                guard match.numberOfRanges > 1 else { continue }
                let nameRange = match.range(at: 1)
                guard nameRange.location != NSNotFound else { continue }
                let name = ns.substring(with: nameRange)
                guard !name.isEmpty, !blockedNames.contains(name) else { continue }
                let key = "\(rule.kind):\(name):\(lines.line(at: nameRange.location))"
                guard seen.insert(key).inserted else { continue }
                found.append(SymbolDeclaration(
                    name: name,
                    kind: rule.kind,
                    line: lines.line(at: nameRange.location)
                ))
            }
        }
        return found.sorted {
            if $0.line != $1.line { return $0.line < $1.line }
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            return $0.name < $1.name
        }
    }

    /// Declarations with their real line span. The span is derived from the
    /// masked text, so a brace inside a string or comment never extends a
    /// block, and an unclosed block honestly stops at its declaration line.
    ///
    /// Braced languages use brace matching (an opening `{` must appear before
    /// the next declaration, otherwise the declaration has no body). Python
    /// uses indentation, because it has no braces to match.
    /// - Input: `text` — String, `language` — String
    /// - Output: [SymbolBlock]
    /// - What: Declarations with their real line span. The span is derived from the masked text, so a brace inside a string or comment never extends a block, and an unclosed block honestly stops at its declaration line.
    /// - Dependencies: `SymbolBlock`, `LineIndex`, `NSNotFound`, `BraceMap`
    package static func blocks(in text: String, language: String) -> [SymbolBlock] {
        let rules = rules(for: language)
        guard !rules.isEmpty, !text.isEmpty else { return [] }
        let masked = mask(text, language: language)
        let ns = masked as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let lines = LineIndex(text: masked)

        var raw: [(name: String, kind: String, matchStart: Int, matchEnd: Int, startLine: Int)] = []
        var seen = Set<String>()
        for rule in rules {
            for match in rule.regex.matches(in: masked, options: [], range: fullRange) {
                guard match.numberOfRanges > 1 else { continue }
                let nameRange = match.range(at: 1)
                guard nameRange.location != NSNotFound else { continue }
                let name = ns.substring(with: nameRange)
                guard !name.isEmpty, !blockedNames.contains(name) else { continue }
                let startLine = lines.line(at: nameRange.location)
                let key = "\(rule.kind):\(name):\(startLine)"
                guard seen.insert(key).inserted else { continue }
                raw.append((
                    name: name,
                    kind: rule.kind,
                    matchStart: match.range.location,
                    matchEnd: match.range.location + match.range.length,
                    startLine: startLine
                ))
            }
        }
        raw.sort {
            if $0.matchStart != $1.matchStart { return $0.matchStart < $1.matchStart }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.kind < $1.kind
        }
        guard !raw.isEmpty else { return [] }

        if language == "python" {
            let split = masked.components(separatedBy: "\n")
            return raw.map { item in
                SymbolBlock(
                    name: item.name,
                    kind: item.kind,
                    startLine: item.startLine,
                    endLine: pythonBlockEnd(startLine: item.startLine, lines: split)
                )
            }
        }

        let braces = BraceMap(text: masked)
        var blocks: [SymbolBlock] = []
        for (index, item) in raw.enumerated() {
            // The opening brace must belong to THIS declaration, so it has to
            // appear before the next declaration starts. A protocol
            // requirement or a stored property has no brace and stays a
            // single line.
            let limit = index + 1 < raw.count ? raw[index + 1].matchStart : ns.length
            var endLine = item.startLine
            if let open = braces.firstOpen(from: item.matchEnd, before: limit),
               let close = braces.close(forOpen: open) {
                endLine = max(item.startLine, lines.line(at: close))
            }
            blocks.append(SymbolBlock(
                name: item.name,
                kind: item.kind,
                startLine: item.startLine,
                endLine: endLine
            ))
        }
        return blocks
    }

    /// Last line of a Python block: blank lines are part of it, and the block
    /// ends at the first non-blank line that is not indented deeper than the
    /// declaration.
    /// - Input: `startLine` — Int, `lines` — [String]
    /// - Output: Int
    /// - What: Last line of a Python block: blank lines are part of it, and the block ends at the first non-blank line that is not indented deeper than the declaration.
    /// - Dependencies: нет
    private static func pythonBlockEnd(startLine: Int, lines: [String]) -> Int {
        guard startLine >= 1, startLine <= lines.count else { return startLine }
        let base = indentation(of: lines[startLine - 1])
        var end = startLine
        var index = startLine
        while index < lines.count {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                index += 1
                continue
            }
            guard indentation(of: line) > base else { break }
            end = index + 1
            index += 1
        }
        return end
    }

    /// - Input: строка.
    /// - Output: глубина отступа.
    /// - What: считает ведущие пробелы (и табы).
    /// - Dependencies: нет.
    private static func indentation(of line: String) -> Int {
        var depth = 0
        for character in line {
            if character == " " { depth += 1 }
            else if character == "\t" { depth += 4 }
            else { break }
        }
        return depth
    }

    /// Matching `{` / `}` offsets over masked text. Attached string and block
    /// comment characters are blanked by `mask`, so they cannot join a pair.
    private struct BraceMap {
        private let opens: [Int]
        private let closes: [Int: Int]

        package init(text: String) {
            let ns = text as NSString
            var stack: [Int] = []
            var openOffsets: [Int] = []
            var closeMap: [Int: Int] = [:]
            var index = 0
            while index < ns.length {
                let character = ns.character(at: index)
                if character == 0x7B {          // {
                    stack.append(index)
                    openOffsets.append(index)
                } else if character == 0x7D {   // }
                    if let open = stack.popLast() {
                        closeMap[open] = index
                    }
                }
                index += 1
            }
            self.opens = openOffsets
            self.closes = closeMap
        }

        /// First opening brace at or after `offset`, and strictly before
        /// `limit`. Binary search keeps this O(log n) per declaration.
        /// - Input: `offset` — Int, `limit` — Int
        /// - Output: Int?
        /// - What: First opening brace at or after `offset`, and strictly before `limit`. Binary search keeps this O(log n) per declaration.
        /// - Dependencies: нет
        package func firstOpen(from offset: Int, before limit: Int) -> Int? {
            guard !opens.isEmpty, offset < limit else { return nil }
            var low = 0
            var high = opens.count
            while low < high {
                let mid = (low + high) / 2
                if opens[mid] < offset { low = mid + 1 } else { high = mid }
            }
            guard low < opens.count, opens[low] < limit else { return nil }
            return opens[low]
        }

        /// - Input: позиция открывающей скобки.
        /// - Output: позиция закрывающей или nil.
        /// - What: читает карту `closes`.
        /// - Dependencies: `closes`.
        package func close(forOpen open: Int) -> Int? {
            closes[open]
        }
    }

    /// Names that look like declarations but never are useful to point at.
    private static let blockedNames: Set<String> = [
        "if", "for", "while", "switch", "catch", "return", "else", "do",
        "sizeof", "new", "delete", "throw", "case", "try", "using", "lock",
        "foreach", "select", "match", "where", "when", "guard", "defer",
    ]

    // MARK: - Rules

    private struct Rule {
        package let kind: String
        package let regex: NSRegularExpression
    }

    /// - Input: язык.
    /// - Output: правила поиска объявлений.
    /// - What: switch по языкам с regex-паттернами.
    /// - Dependencies: `Rule`.
    private static func rules(for language: String) -> [Rule] {
        let patterns: [(kind: String, pattern: String)]
        switch language {
        case "swift":
            // Attributes may precede declarations (`@Test`, `@MainActor`,
            // `@discardableResult`); without them every annotated symbol was
            // invisible to the graph.
            let attributes = #"(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)\n]*\))?[ \t]+)*"#
            patterns = [
                ("func", #"^[ \t]*"# + attributes + #"(?:(?:public|private|internal|fileprivate|open|static|final|override|mutating|nonisolated|convenience|required)[ \t]+)*func[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#),
                ("type", #"^[ \t]*"# + attributes + #"(?:(?:public|private|internal|fileprivate|open|final)[ \t]+)*(?:class|struct|enum|protocol|actor|extension)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#),
                ("var", #"^[ \t]*"# + attributes + #"(?:(?:public|private|internal|fileprivate|open|static|final|lazy|weak|unowned|override|nonisolated)[ \t]+)*(?:var|let)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#)
            ]
        case "python":
            patterns = [
                ("func", #"^[ \t]*def[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#),
                ("type", #"^[ \t]*class[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#)
            ]
        case "javascript", "typescript", "html", "htm":
            // HTML: символы берутся только из содержимого <script> — маска
            // ниже зануляет всё вне скриптов, поэтому JS-правила безопасны.
            patterns = [
                ("func", #"^[ \t]*(?:export[ \t]+)?(?:default[ \t]+)?(?:async[ \t]+)?function[ \t]*\*?[ \t]*([A-Za-z_$][A-Za-z0-9_$]*)"#),
                ("type", #"^[ \t]*(?:export[ \t]+)?(?:default[ \t]+)?(?:declare[ \t]+)?(?:abstract[ \t]+)?class[ \t]+([A-Za-z_$][A-Za-z0-9_$]*)"#),
                ("type", #"^[ \t]*(?:export[ \t]+)?(?:declare[ \t]+)?interface[ \t]+([A-Za-z_$][A-Za-z0-9_$]*)"#),
                ("type", #"^[ \t]*(?:export[ \t]+)?type[ \t]+([A-Za-z_$][A-Za-z0-9_$]*)[ \t]*="#),
                ("var", #"^[ \t]*(?:export[ \t]+)?(?:const|let|var)[ \t]+([A-Za-z_$][A-Za-z0-9_$]*)"#)
            ]
        case "go":
            patterns = [
                ("func", #"^[ \t]*func[ \t]+(?:\([^)]*\)[ \t]*)?([A-Za-z_][A-Za-z0-9_]*)"#),
                ("type", #"^[ \t]*type[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]+(?:struct|interface)"#)
            ]
        case "rust":
            patterns = [
                ("func", #"^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?(?:async[ \t]+)?(?:unsafe[ \t]+)?fn[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#),
                ("type", #"^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?(?:struct|enum|trait|union)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#),
                ("type", #"^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?type[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#)
            ]
        case "java", "c", "cpp":
            patterns = [
                ("type", #"^[ \t]*(?:(?:public|private|protected|static|final|abstract|sealed)[ \t]+)*class[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#),
                ("type", #"^[ \t]*(?:typedef[ \t]+)?struct[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#),
                ("func", #"^[ \t]*(?:(?:public|private|protected|static|final|abstract|synchronized|native|default|virtual|inline|extern)[ \t]+)*(?:[A-Za-z_][A-Za-z0-9_]*(?:<[^>{}()]*>)?[ \t]*\*?[ \t]*)([A-Za-z_][A-Za-z0-9_]*)[ \t]*\("#)
            ]
        default:
            patterns = []
        }
        return patterns.compactMap { kind, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
                return nil
            }
            return Rule(kind: kind, regex: regex)
        }
    }

    // MARK: - Line index

    /// Maps UTF-16 offsets to 1-based line numbers.
    private struct LineIndex {
        private let starts: [Int]

        package init(text: String) {
            var values: [Int] = [0]
            let ns = text as NSString
            var index = 0
            while index < ns.length {
                let character = ns.character(at: index)
                if character == 0x0A {
                    values.append(index + 1)
                }
                index += 1
            }
            starts = values
        }

        /// - Input: смещение.
        /// - Output: номер строки (1-based).
        /// - What: бинарный поиск по starts.
        /// - Dependencies: `starts`.
        package func line(at offset: Int) -> Int {
            var low = 0
            var high = starts.count - 1
            var result = 1
            while low <= high {
                let mid = (low + high) / 2
                if starts[mid] <= offset {
                    result = mid + 1
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            return result
        }
    }
}

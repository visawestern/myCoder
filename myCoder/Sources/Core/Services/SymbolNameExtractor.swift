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

    // MARK: - Masking (comments and strings keep their line numbers)

    /// Comment/string-free view of the source. Call extraction needs the same
    /// masking as symbol extraction, so a call-looking word inside a string or
    /// comment is never recorded as an edge.
    /// - Input: `text` — String, `language` — String
    /// - Output: String
    /// - What: Comment/string-free view of the source. Call extraction needs the same masking as symbol extraction, so a call-looking word inside a string or comment is never recorded as an edge.
    /// - Dependencies: нет
    package static func maskedText(_ text: String, language: String) -> String {
        mask(text, language: language)
    }

    /// Replaces comment and string contents with spaces so a declaration
    /// mentioned inside a comment or a string literal is not reported.
    /// Newlines are preserved, so line numbers of real code do not shift.
    /// - Input: `text` — String, `language` — String
    /// - Output: String
    /// - What: Replaces comment and string contents with spaces so a declaration mentioned inside a comment or a string literal is not reported. Newlines are preserved, so line numbers of real code do not shift.
    /// - Dependencies: `UInt8`, `UTF8.self`
    private static func mask(_ text: String, language: String) -> String {
        // Byte-level walk. The board is rebuilt on every send and preview, so
        // this runs over the whole indexed project (12 MB on myCoder itself).
        // Building `Array(token)` inside `matches` per character made the walk
        // allocate millions of tiny arrays: masking one 700 KB file took 1.2 s
        // and the real board needed 22.8 s (live preview audit 2026-11-11).
        // Tokens are converted to bytes once; replacing a non-newline byte
        // with a space keeps the output valid UTF-8.
        var bytes = Array(text.utf8)
        guard !bytes.isEmpty else { return text }
        // Standalone HTML: индексируется только JavaScript внутри <script>;
        // разметка и проза вне скриптов зануляются до обычной JS-маски.
        let isHTML = language == "html" || language == "htm"
        if isHTML {
            bytes = blankOutsideScriptContents(bytes)
        }
        let effectiveLanguage = isHTML ? "javascript" : language
        var out = bytes
        let lineTokens = lineCommentTokens(for: effectiveLanguage).map { Array($0.utf8) }
        let blockTokens = blockCommentTokens(for: effectiveLanguage).map {
            (Array($0.0.utf8), Array($0.1.utf8))
        }
        let quotes = Set(quoteCharacters(for: effectiveLanguage).compactMap { $0.asciiValue })
        let tripleTokens: [[UInt8]] = effectiveLanguage == "python"
            ? [Array("\"\"\"".utf8), Array("'''".utf8)]
            : []

        var index = 0
        let count = bytes.count
        while index < count {
            let byte = bytes[index]
            if byte == 10 { // "\n"
                index += 1
                continue
            }
            // Block comment.
            if let token = blockTokens.first(where: { matches(bytes, at: index, token: $0.0) }) {
                let end = find(bytes, from: index + token.0.count, token: token.1) ?? count
                blank(&out, from: index, to: end)
                index = end
                continue
            }
            // Line comment.
            if lineTokens.contains(where: { matches(bytes, at: index, token: $0) }) {
                var end = index
                while end < count && bytes[end] != 10 { end += 1 }
                blank(&out, from: index, to: end)
                index = end
                continue
            }
            // Triple-quoted string (python).
            if let token = tripleTokens.first(where: { matches(bytes, at: index, token: $0) }) {
                var end = index + token.count
                while end < count && !matches(bytes, at: end, token: token) { end += 1 }
                end = min(end + token.count, count)
                blank(&out, from: index, to: end)
                index = end
                continue
            }
            // Single-line string.
            if quotes.contains(byte) {
                var end = index + 1
                while end < count && bytes[end] != 10 {
                    if bytes[end] == 92 { // "\\"
                        end += 2
                        continue
                    }
                    if bytes[end] == byte {
                        end += 1
                        break
                    }
                    end += 1
                }
                let stop = min(end, count)
                blank(&out, from: index, to: stop)
                index = stop
                continue
            }
            index += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// - Input: язык.
    /// - Output: маркеры строчных комментариев.
    /// - What: switch по языкам.
    /// - Dependencies: нет.
    private static func lineCommentTokens(for language: String) -> [String] {
        switch language {
        case "swift", "javascript", "typescript", "java", "c", "cpp", "go", "rust":
            return ["//"]
        case "python", "shell", "yaml", "ruby":
            return ["#"]
        default:
            return []
        }
    }

    /// - Input: язык.
    /// - Output: пары маркеров блочных комментариев.
    /// - What: switch по языкам.
    /// - Dependencies: нет.
    private static func blockCommentTokens(for language: String) -> [(String, String)] {
        switch language {
        case "swift", "javascript", "typescript", "java", "c", "cpp", "go", "rust":
            return [("/*", "*/")]
        default:
            return []
        }
    }

    /// - Input: язык.
    /// - Output: символы кавычек.
    /// - What: switch по языкам.
    /// - Dependencies: нет.
    private static func quoteCharacters(for language: String) -> Set<Character> {
        switch language {
        case "python", "javascript", "typescript", "rust":
            return ["\"", "'"]
        case "swift", "java", "c", "cpp", "go":
            return ["\""]
        default:
            return []
        }
    }

    /// - Input: байты HTML-документа.
    /// - Output: те же байты, где всё вне содержимого `<script>…</script>`
    ///   заменено пробелами (переводы строк сохранены, номера строк не едут).
    /// - What: standalone-HTML индексируется как JavaScript внутри скриптов,
    ///   а разметка и проза вне их символами не становятся.
    /// - Dependencies: нет.
    private static func blankOutsideScriptContents(_ bytes: [UInt8]) -> [UInt8] {
        var out = bytes
        let blank = { (start: Int, end: Int) in
            for index in start..<min(end, out.count) where out[index] != 10 {
                out[index] = 32
            }
        }
        let openTag = Array("<script".utf8)
        let closeTag = Array("</script".utf8)
        var cursor = 0
        while cursor < out.count {
            guard let open = findInsensitive(out, from: cursor, token: openTag) else {
                blank(cursor, out.count)
                break
            }
            blank(cursor, open)
            guard let gt = findByte(out, from: open, byte: 62) else {
                blank(open, out.count)
                break
            }
            blank(open, gt + 1)
            guard let close = findInsensitive(out, from: gt + 1, token: closeTag) else { break }
            cursor = close
        }
        return out
    }

    /// - Input: байты, стартовая позиция и токен в нижнем регистре.
    /// - Output: индекс первого совпадения без учёта регистра ASCII или nil.
    /// - What: поиск тегов `<script` в HTML с любым регистром букв.
    /// - Dependencies: нет.
    private static func findInsensitive(_ bytes: [UInt8], from start: Int, token: [UInt8]) -> Int? {
        guard !token.isEmpty else { return nil }
        var index = max(0, start)
        while index + token.count <= bytes.count {
            var matched = true
            for offset in 0..<token.count {
                var a = bytes[index + offset]
                var b = token[offset]
                if a >= 65 && a <= 90 { a += 32 }
                if b >= 65 && b <= 90 { b += 32 }
                if a != b {
                    matched = false
                    break
                }
            }
            if matched { return index }
            index += 1
        }
        return nil
    }

    /// - Input: байты, стартовая позиция и искомый байт.
    /// - Output: индекс первого вхождения байта с позиции или nil.
    /// - What: поиск конца открывающего тега `<script …>`.
    /// - Dependencies: нет.
    private static func findByte(_ bytes: [UInt8], from start: Int, byte: UInt8) -> Int? {
        var index = max(0, start)
        while index < bytes.count {
            if bytes[index] == byte { return index }
            index += 1
        }
        return nil
    }

    /// - Input: байты, позиция, токен.
    /// - Output: true, если токен совпадает в позиции.
    /// - What: посимвольное сравнение с границами.
    /// - Dependencies: нет.
    private static func matches(_ bytes: [UInt8], at index: Int, token: [UInt8]) -> Bool {
        guard !token.isEmpty, index >= 0, index + token.count <= bytes.count else { return false }
        for offset in 0..<token.count where bytes[index + offset] != token[offset] {
            return false
        }
        return true
    }

    /// - Input: байты, старт, токен.
    /// - Output: позиция токена или nil.
    /// - What: линейный поиск через matches.
    /// - Dependencies: `matches`.
    private static func find(_ bytes: [UInt8], from start: Int, token: [UInt8]) -> Int? {
        guard !token.isEmpty else { return nil }
        var index = max(0, start)
        while index + token.count <= bytes.count {
            if matches(bytes, at: index, token: token) { return index }
            index += 1
        }
        return nil
    }

    /// - Input: байты и границы.
    /// - Output: нет.
    /// - What: заменяет диапазон пробелами, сохраняя длины.
    /// - Dependencies: нет.
    private static func blank(_ bytes: inout [UInt8], from start: Int, to end: Int) {
        var index = max(0, start)
        let stop = min(end, bytes.count)
        while index < stop {
            if bytes[index] != 10 { bytes[index] = 32 }
            index += 1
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

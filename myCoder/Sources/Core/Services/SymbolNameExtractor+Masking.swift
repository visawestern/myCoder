import Foundation

extension SymbolNameExtractor {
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
    static func mask(_ text: String, language: String) -> String {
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
}

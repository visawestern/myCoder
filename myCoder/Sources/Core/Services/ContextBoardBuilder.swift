import Foundation

/// One file of the context board — a compact, structured view of a project
/// file. The LOCAL model reads the board to name real functions, types and
/// variables; it never writes code (user directive D7).
package struct ContextBoardEntry: Equatable, Identifiable {
    package let path: String
    package let language: String
    package let size: Int
    /// File modification time — newer files win ties in `CandidateRanker`.
    package let lastModified: TimeInterval
    package let symbols: [SymbolDeclaration]
    package let imports: [String]
    /// First documentation line of the file, when there is one.
    package let doc: String?
    /// Lowercased identifiers of the file, for cheap full-text matching
    /// without keeping the whole source in the board.
    package let searchTokens: Set<String>
    /// Stable id — the relative path.
    package var id: String { path }
    package init(path: String, language: String, size: Int, lastModified: TimeInterval, symbols: [SymbolDeclaration], imports: [String], doc: String? = nil, searchTokens: Set<String>) {
        self.path = path
        self.language = language
        self.size = size
        self.lastModified = lastModified
        self.symbols = symbols
        self.imports = imports
        self.doc = doc
        self.searchTokens = searchTokens
    }
}

/// The whole project as a structured map: paths, symbols, imports, docs.
/// Built locally and for free from the file index.
package struct ContextBoard: Equatable {
    package let projectPath: String
    package let entries: [ContextBoardEntry]
    package let builtAt: Date

    package var fileCount: Int { entries.count }
    package init(projectPath: String, entries: [ContextBoardEntry], builtAt: Date) {
        self.projectPath = projectPath
        self.entries = entries
        self.builtAt = builtAt
    }
}

/// Builds the context board from the file index.
package enum ContextBoardBuilder {

    /// - Input: путь проекта, записи, лимиты символов/импортов, дата.
    /// - Output: доска контекста.
    /// - What: собирает файлы, символы, импорты и документацию в единую доску.
    /// - Dependencies: `FileIndexRecord`, `ContextBoard`, `imports(in:language:)`, `documentation(in:language:)`.
    package static func build(projectPath: String,
                      records: [FileIndexRecord],
                      maxSymbolsPerFile: Int = 60,
                      maxImportsPerFile: Int = 20,
                      now: Date = Date()) -> ContextBoard {
        let entries: [ContextBoardEntry] = records.compactMap { record in
            guard !ProjectFileIndexLogic.isSecretFile(relativePath: record.path) else { return nil }
            guard record.language.caseInsensitiveCompare("binary") != .orderedSame else { return nil }
            guard let text = record.searchableText, !text.isEmpty else { return nil }
            let symbols = Array(
                SymbolNameExtractor.declarations(in: text, language: record.language)
                    .prefix(max(0, maxSymbolsPerFile))
            )
            let imports = Array(
                imports(in: text, language: record.language)
                    .prefix(max(0, maxImportsPerFile))
            )
            return ContextBoardEntry(
                path: record.path,
                language: record.language,
                size: record.size,
                lastModified: record.lastModified,
                symbols: symbols,
                imports: imports,
                doc: documentation(in: text, language: record.language),
                searchTokens: tokens(in: text)
            )
        }
        return ContextBoard(projectPath: projectPath, entries: entries, builtAt: now)
    }

    /// Unique lowercased identifiers of the file, capped so the board stays a
    /// map rather than a copy of the sources.
    /// - Input: `text` — String, `limit` — Int
    /// - Output: Set<String>
    /// - What: Unique lowercased identifiers of the file, capped so the board stays a map rather than a copy of the sources.
    /// - Dependencies: `UInt8`, `UTF8.self`
    package static func tokens(in text: String, limit: Int = 400) -> Set<String> {
        // Hot path: called once per file on every send. A scalar-by-scalar walk
        // with `CharacterSet.contains` cost ~10 ms per 60 KB file, which alone
        // stalled a send for seconds on a real project (live run 2026-11-04).
        // A UTF-8 byte walk is the same rule for ASCII identifiers — which is
        // what source code is — at a fraction of the cost.
        var result = Set<String>()
        result.reserveCapacity(min(limit, 256))
        // Accumulate bytes and decode once per token. Appending `Character`
        // per byte was measurable on a 12 MB project index (live audit
        // 2026-11-11). Scalars are counted explicitly because `count` here
        // would be bytes, not characters.
        var current: [UInt8] = []
        current.reserveCapacity(32)
        var scalarCount = 0
        for byte in text.utf8 {
            let isWord = (byte >= 48 && byte <= 57)      // 0-9
                || (byte >= 65 && byte <= 90)            // A-Z
                || (byte >= 97 && byte <= 122)           // a-z
                || byte == 95                            // _
                || byte >= 128                           // non-ASCII identifier part
            if isWord {
                current.append(byte)
                if byte & 0xC0 != 0x80 { scalarCount += 1 }
            } else if !current.isEmpty {
                if scalarCount >= 3 {
                    result.insert(String(decoding: current, as: UTF8.self).lowercased())
                }
                current.removeAll(keepingCapacity: true)
                scalarCount = 0
                if result.count >= limit { return result }
            }
        }
        if !current.isEmpty, scalarCount >= 3 {
            result.insert(String(decoding: current, as: UTF8.self).lowercased())
        }
        return result
    }

    /// The text the local model reads. One compact block per file.
    /// - Input: `board` — ContextBoard
    /// - Output: String
    /// - What: The text the local model reads. One compact block per file.
    /// - Dependencies: `ContextBoard`
    package static func render(_ board: ContextBoard) -> String {
        guard !board.entries.isEmpty else { return "" }
        var lines: [String] = []
        for entry in board.entries {
            var header = "### \(entry.path) (\(entry.language), \(entry.size) bytes)"
            if let doc = entry.doc, !doc.isEmpty {
                header += "\n# \(doc)"
            }
            lines.append(header)
            if !entry.imports.isEmpty {
                lines.append("imports: " + entry.imports.joined(separator: ", "))
            }
            if !entry.symbols.isEmpty {
                // `name@line` — the model must cite real lines, so the board
                // has to show them. Without a line every range is a guess.
                let rendered = entry.symbols.map { "\($0.name)@\($0.line)(\($0.kind))" }
                    .joined(separator: ", ")
                lines.append("symbols: " + rendered)
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Imports

    /// - Input: текст и язык.
    /// - Output: список импортируемых модулей.
    /// - What: пропускает языки без import-синтаксиса и парсит строки через `importModule`.
    /// - Dependencies: `supportsImports`, `importModule`.
    package static func imports(in text: String, language: String) -> [String] {
        // Markdown, JSON, images-as-text and other non-code files have no
        // import syntax; skipping them avoids splitting every line of the
        // whole index for a nil result (live audit 2026-11-11).
        guard supportsImports(language: language) else { return [] }
        var result: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if let module = importModule(line, language: language) {
                if !result.contains(module) { result.append(module) }
            }
        }
        return result
    }

    /// - Input: язык.
    /// - Output: true, если у языка есть import-синтаксис.
    /// - What: whitelist языков.
    /// - Dependencies: нет.
    private static func supportsImports(language: String) -> Bool {
        switch language {
        case "swift", "python", "javascript", "typescript", "go", "rust", "java":
            return true
        default:
            return false
        }
    }

    /// - Input: строка и язык.
    /// - Output: имя модуля или nil.
    /// - What: разбирает import-строки под конкретный язык.
    /// - Dependencies: нет.
    private static func importModule(_ line: String, language: String) -> String? {
        switch language {
        case "swift":
            if line.hasPrefix("import ") || line.hasPrefix("@testable import ") {
                let module = line
                    .replacingOccurrences(of: "@testable import ", with: "")
                    .replacingOccurrences(of: "import ", with: "")
                    .trimmingCharacters(in: .whitespaces)
                return module.isEmpty ? nil : module
            }
            return nil
        case "python":
            if line.hasPrefix("import ") {
                return String(line.dropFirst("import ".count)).trimmingCharacters(in: .whitespaces)
            }
            if line.hasPrefix("from ") {
                // `from foo import bar` → модуль "foo", а не ключевое слово
                // "from" (первый пробел — сразу после "from"). Ищем пробел
                // в остатке строки после префикса (аналог CodeIndexModels).
                let rest = line.dropFirst("from ".count)
                let space = rest.firstIndex(of: " ") ?? rest.endIndex
                let module = String(rest[..<space]).trimmingCharacters(in: .whitespaces)
                return module.isEmpty ? nil : module
            }
            return nil
        case "javascript", "typescript":
            if line.hasPrefix("import ") {
                guard let from = line.range(of: " from ") else { return nil }
                let tail = line[from.upperBound...].trimmingCharacters(in: .whitespaces)
                return tail.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            }
            return nil
        case "go":
            if line.hasPrefix("import ") {
                let tail = String(line.dropFirst("import ".count)).trimmingCharacters(in: .whitespaces)
                return tail.trimmingCharacters(in: CharacterSet(charactersIn: "\"`"))
            }
            return nil
        case "rust":
            if line.hasPrefix("use ") {
                let tail = String(line.dropFirst("use ".count)).trimmingCharacters(in: .whitespaces)
                return tail.split(separator: " ").first.map(String.init)
            }
            return nil
        case "java":
            if line.hasPrefix("import ") {
                let tail = String(line.dropFirst("import ".count)).trimmingCharacters(in: .whitespaces)
                return tail.trimmingCharacters(in: CharacterSet(charactersIn: ";"))
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: - Documentation

    /// - Input: текст и язык.
    /// - Output: doc-комментарий или nil.
    /// - What: для swift собирает идущие подряд doc-строки.
    /// - Dependencies: нет.
    package static func documentation(in text: String, language: String) -> String? {
        switch language {
        case "swift":
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                if line.hasPrefix("///") {
                    let value = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty { return value }
                } else if line.hasPrefix("//") || line.hasPrefix("import ") {
                    continue
                } else {
                    return nil
                }
            }
            return nil
        case "python":
            guard let start = text.range(of: "\"\"\""),
                  let end = text.range(of: "\"\"\"", range: start.upperBound..<text.endIndex) else {
                return nil
            }
            let body = text[start.upperBound..<end.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? nil : body.split(separator: "\n").first.map(String.init)
        case "javascript", "typescript", "java", "c", "cpp":
            guard let start = text.range(of: "/**") else { return nil }
            let tail = text[start.upperBound...]
            let firstLine = tail.split(separator: "\n").first.map(String.init) ?? ""
            let cleaned = firstLine
                .replacingOccurrences(of: "*/", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " *"))
            return cleaned.isEmpty ? nil : cleaned
        default:
            return nil
        }
    }
}

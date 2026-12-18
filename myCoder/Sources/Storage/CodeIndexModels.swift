import Foundation
import MyCoderCore

/// What a directed edge in the code graph means. Every edge is one of these —
/// there is no free-form "related" relation, so the graph can only state facts
/// it extracted from source.
package enum CodeEdgeKind: String, Codable, CaseIterable, Sendable {
    /// file → symbol: this file declares the symbol.
    case declares
    /// symbol → symbol: a type/extension contains a member.
    case contains
    /// symbol/file → symbol: source calls the callee.
    case calls
    /// file → file: one file imports another project file.
    case imports
    /// test symbol/file → production symbol: a test exercises it.
    case tests
}

/// How strongly an edge is supported by source.
///
/// `exact` — resolved unambiguously, or the call/import was found verbatim.
/// `heuristic` — more than one candidate exists and the chosen one follows a
/// documented convention; it is labelled and never presented as a fact.
/// `unresolved` — the target is outside the indexed project (or the name is
/// ambiguous beyond a convention). These are produced for diagnostics and are
/// never persisted, so they can never reach evidence.
package enum CodeEdgeConfidence: String, Codable, CaseIterable, Sendable {
    case exact
    case heuristic
    case unresolved

    package var rank: Int {
        switch self {
        case .exact: return 2
        case .heuristic: return 1
        case .unresolved: return 0
        }
    }
}

/// Stable node ids shared by every edge and by the tools. File nodes use
/// `file:<path>`; symbol nodes embed everything needed to find the row again.
package enum CodeNode {
    /// - Input: путь.
    /// - Output: id узла `file:<path>`.
    /// - What: единый формат файлового узла.
    /// - Dependencies: нет.
    package static func file(_ path: String) -> String {
        "file:\(path)"
    }

    /// - Input: id узла.
    /// - Output: путь или nil.
    /// - What: срезает префикс `file:`.
    /// - Dependencies: нет.
    package static func filePath(of nodeID: String) -> String? {
        guard nodeID.hasPrefix("file:") else { return nil }
        return String(nodeID.dropFirst("file:".count))
    }
}

package struct CodeSymbol: Codable, Equatable, Sendable {
    /// Project-relative path.
    package let path: String
    package let name: String
    /// "func" | "type" | "var"
    package let kind: String
    /// 1-based, inclusive.
    package let startLine: Int
    /// 1-based, inclusive.
    package let endLine: Int

    package var id: String {
        CodeSymbol.makeID(path: path, kind: kind, name: name, startLine: startLine)
    }

    /// - Input: путь, вид, имя, стартовая строка.
    /// - Output: id символа.
    /// - What: склеивает `symbol:<path>#<kind>:<name>@<line>`.
    /// - Dependencies: нет.
    package static func makeID(path: String, kind: String, name: String, startLine: Int) -> String {
        "symbol:\(path)#\(kind):\(name)@\(startLine)"
    }
    package init(path: String, name: String, kind: String, startLine: Int, endLine: Int) {
        self.path = path
        self.name = name
        self.kind = kind
        self.startLine = startLine
        self.endLine = endLine
    }
}

package struct CodeEdge: Codable, Equatable, Sendable {
    package let from: String
    package let to: String
    package let kind: CodeEdgeKind
    package let confidence: CodeEdgeConfidence
    package init(from: String, to: String, kind: CodeEdgeKind, confidence: CodeEdgeConfidence) {
        self.from = from
        self.to = to
        self.kind = kind
        self.confidence = confidence
    }
}

/// A call found in source, before it is resolved against the project. The
/// caller is the innermost symbol containing the call site, or nil when the
/// call happens at file scope.
package struct CodeRawCall: Codable, Equatable, Sendable {
    package let callerID: String?
    package let callee: String
    package let line: Int
    package init(callerID: String? = nil, callee: String, line: Int) {
        self.callerID = callerID
        self.callee = callee
        self.line = line
    }
}

package struct CodeRawImport: Codable, Equatable, Sendable {
    package let module: String
    package let line: Int
    package init(module: String, line: Int) {
        self.module = module
        self.line = line
    }
}

/// Everything the graph needs from one file. This is also what is persisted,
/// so a global edge rebuild never has to re-read the disk.
package struct CodeFileExtraction: Codable, Equatable, Sendable {
    package let path: String
    package let language: String
    package let symbols: [CodeSymbol]
    package let imports: [CodeRawImport]
    package let calls: [CodeRawCall]
    package init(path: String, language: String, symbols: [CodeSymbol], imports: [CodeRawImport], calls: [CodeRawCall]) {
        self.path = path
        self.language = language
        self.symbols = symbols
        self.imports = imports
        self.calls = calls
    }
}

// MARK: - Extraction

package enum CodeIndexExtractor {

    /// Call-shaped words that are language syntax, not symbols. A cap keeps a
    /// generated file from flooding the graph.
    private static let ignoredCallNames: Set<String> = [
        "if", "for", "while", "switch", "catch", "guard", "return", "func",
        "init", "deinit", "subscript", "print", "super", "self", "new",
        "sizeof", "typeof", "await", "try", "throw", "in", "is", "as",
        "case", "where", "when", "match", "do", "else", "repeat", "defer"
    ]

    package static let maxSymbolsPerFile = 500

    /// - Input: путь, текст, язык.
    /// - Output: извлечённые символы, вызовы и импорты.
    /// - What: режет блоки символов по лимиту и собирает структуру файла.
    /// - Dependencies: `SymbolNameExtractor`, `calls(in:language:symbols:)`, `imports(in:language:)`, `CodeFileExtraction`.
    package static func extract(path: String, text: String, language: String) -> CodeFileExtraction {
        let blocks = Array(SymbolNameExtractor.blocks(in: text, language: language)
            .prefix(maxSymbolsPerFile))
        let symbols = blocks.map {
            CodeSymbol(
                path: path,
                name: $0.name,
                kind: $0.kind,
                startLine: $0.startLine,
                endLine: $0.endLine
            )
        }
        return CodeFileExtraction(
            path: path,
            language: language,
            symbols: symbols,
            imports: imports(in: text, language: language),
            calls: calls(in: text, language: language, symbols: symbols)
        )
    }

    /// A path is a test when the layout or the filename says so. This decides
    /// only whether `tests` edges are emitted; it never hides a file from
    /// search.
    /// - Input: `path` — String
    /// - Output: Bool
    /// - What: A path is a test when the layout or the filename says so. This decides only whether `tests` edges are emitted; it never hides a file from search.
    /// - Dependencies: `Tests`
    package static func isTestPath(_ path: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        if components.contains(where: { ["Tests", "tests", "test", "__tests__", "spec"].contains($0) }) {
            return true
        }
        let base = (path as NSString).lastPathComponent.lowercased()
        if base.hasSuffix("tests.swift") || base.hasSuffix("_test.go")
            || base.hasSuffix(".test.ts") || base.hasSuffix(".spec.ts")
            || base.hasSuffix(".test.js") || base.hasSuffix(".spec.js")
            || base.hasSuffix(".test.tsx") || base.hasSuffix(".spec.tsx") {
            return true
        }
        if base.hasPrefix("test_") && base.hasSuffix(".py") { return true }
        return false
    }

    // MARK: Calls

    /// - Input: текст, язык, символы.
    /// - Output: сырые вызовы с привязкой к символам.
    /// - What: маскирует текст и ищет вызовы регуляркой.
    /// - Dependencies: `SymbolNameExtractor.maskedText`, `innermostSymbol`, `precededByFuncKeyword`.
    private static func calls(in text: String,
                              language: String,
                              symbols: [CodeSymbol]) -> [CodeRawCall] {
        guard !symbols.isEmpty else { return [] }
        let masked = SymbolNameExtractor.maskedText(text, language: language)
        guard let regex = AppLog.attempt("Compile call-site regex", {
            try NSRegularExpression(pattern: #"([A-Za-z_][A-Za-z0-9_]*)[ \t]*\("#)
        }) else { return [] }
        let ns = masked as NSString
        let lines = SourceLineMap(text: masked)
        let declarations = Set(symbols.map { "\($0.name)|\($0.startLine)" })
        var seen = Set<String>()
        var calls: [CodeRawCall] = []

        for match in regex.matches(in: masked, options: [], range: NSRange(location: 0, length: ns.length)) {
            let nameRange = match.range(at: 1)
            guard nameRange.location != NSNotFound else { continue }
            let name = ns.substring(with: nameRange)
            guard !name.isEmpty, !ignoredCallNames.contains(name) else { continue }
            let line = lines.line(at: nameRange.location)
            // The declaration itself is not a call.
            guard !declarations.contains("\(name)|\(line)") else { continue }
            if precededByFuncKeyword(ns: ns, at: nameRange.location) { continue }

            let caller = innermostSymbol(symbols, containing: line)
            let key = "\(caller?.id ?? "file")|\(name)"
            guard seen.insert(key).inserted else { continue }
            calls.append(CodeRawCall(callerID: caller?.id, callee: name, line: line))
        }
        return calls
    }

    /// - Input: строка и смещение.
    /// - Output: true, если перед смещением `func`.
    /// - What: смотрит 12 символов префикса.
    /// - Dependencies: нет.
    private static func precededByFuncKeyword(ns: NSString, at offset: Int) -> Bool {
        let start = max(0, offset - 12)
        let prefix = ns.substring(with: NSRange(location: start, length: offset - start))
        return prefix.hasSuffix("func ") || prefix.hasSuffix("func\t")
    }

    /// - Input: символы и строка.
    /// - Output: самый вложенный символ, содержащий строку.
    /// - What: минимизирует span среди содержащих.
    /// - Dependencies: `CodeSymbol`.
    private static func innermostSymbol(_ symbols: [CodeSymbol], containing line: Int) -> CodeSymbol? {
        var best: CodeSymbol?
        var bestSpan = Int.max
        for symbol in symbols where symbol.startLine <= line && line <= symbol.endLine {
            let span = symbol.endLine - symbol.startLine
            if span < bestSpan
                || (span == bestSpan && symbol.startLine > (best?.startLine ?? -1)) {
                best = symbol
                bestSpan = span
            }
        }
        return best
    }

    // MARK: Imports

    /// - Input: текст и язык.
    /// - Output: сырые импорты.
    /// - What: по языку выбирает regex-паттерны и собирает совпадения.
    /// - Dependencies: `NSRegularExpression`, `CodeRawImport`.
    private static func imports(in text: String, language: String) -> [CodeRawImport] {
        let patterns: [String]
        switch language {
        case "swift":
            patterns = [#"^[ \t]*(?:@testable[ \t]+)?import[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#]
        case "javascript", "typescript", "html", "htm":
            patterns = [
                #"^[ \t]*import[ \t]+(?:[^'"]*?[ \t]+from[ \t]+)?['"]([^'"]+)['"]"#,
                #"^[ \t]*(?:const|let|var)[ \t]+[A-Za-z_$][A-Za-z0-9_$]*[ \t]*=[ \t]*require\([ \t]*['"]([^'"]+)['"]"#
            ]
        case "python":
            patterns = [
                #"^[ \t]*from[ \t]+([A-Za-z_.][A-Za-z0-9_.]*)[ \t]+import"#,
                #"^[ \t]*import[ \t]+([A-Za-z_][A-Za-z0-9_.]*)"#
            ]
        case "go":
            patterns = [#"^[ \t]*import[ \t]+(?:[A-Za-z_.][A-Za-z0-9_.]*[ \t]+)?[`"]([^`"]+)[`"]"#]
        case "rust":
            patterns = [#"^[ \t]*use[ \t]+([A-Za-z_][A-Za-z0-9_:]*)"#]
        case "java":
            patterns = [#"^[ \t]*import[ \t]+(?:static[ \t]+)?([A-Za-z_][A-Za-z0-9_.]*)"#]
        case "c", "cpp":
            patterns = [#"^[ \t]*#[ \t]*include[ \t]+[<"]([^>"]+)[>"]"#]
        case "ruby":
            patterns = [#"^[ \t]*require(?:_relative)?[ \t]+['"]([^'"]+)['"]"#]
        default:
            patterns = []
        }
        guard !patterns.isEmpty else { return [] }

        let ns = text as NSString
        let lines = SourceLineMap(text: text)
        var result: [CodeRawImport] = []
        var seen = Set<String>()
        for pattern in patterns {
            guard let regex = AppLog.attempt("Compile import regex \(pattern)", {
                try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
            }) else {
                continue
            }
            for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
                guard match.numberOfRanges > 1 else { continue }
                let range = match.range(at: 1)
                guard range.location != NSNotFound else { continue }
                let module = ns.substring(with: range).trimmingCharacters(in: .whitespaces)
                guard !module.isEmpty, seen.insert(module).inserted else { continue }
                result.append(CodeRawImport(module: module, line: lines.line(at: range.location)))
            }
        }
        return result
    }
}

/// Maps UTF-16 offsets to 1-based line numbers with a binary search, so call
/// extraction does not rescan the file per call.
package struct SourceLineMap {
    private let starts: [Int]

    package init(text: String) {
        var values: [Int] = [0]
        let ns = text as NSString
        var index = 0
        while index < ns.length {
            if ns.character(at: index) == 0x0A {
                values.append(index + 1)
            }
            index += 1
        }
        starts = values
    }

    /// - Input: смещение в тексте.
    /// - Output: номер строки (1-based).
    /// - What: бинарный поиск по `starts`.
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

// MARK: - Graph

/// Builds the whole graph from per-file extractions. Pure and deterministic:
/// the same inputs always produce the same edges in the same order.
///
/// Resolution rules, in order: one candidate → exact; several candidates with
/// exactly one in the calling file → exact; several with no same-file winner →
/// heuristic to the first by path/line; none → unresolved.

/// One row of `<prefix>_code_files`: what the index currently believes about a file.
package struct CodeIndexFileState: Equatable, Sendable {
    package let path: String
    package let language: String
    package let hash: String
    package let size: Int
    package let mtime: Double
    package let isStale: Bool

    package init(path: String, language: String, hash: String, size: Int, mtime: Double, isStale: Bool) {
        self.path = path
        self.language = language
        self.hash = hash
        self.size = size
        self.mtime = mtime
        self.isStale = isStale
    }
}

package struct CodeIndexCounts: Equatable, Sendable {
    package let files: Int
    package let staleFiles: Int
    package let symbols: Int
    package let edges: Int

    package init(files: Int, staleFiles: Int, symbols: Int, edges: Int) {
        self.files = files
        self.staleFiles = staleFiles
        self.symbols = symbols
        self.edges = edges
    }
}

package enum CodeIndexError: LocalizedError {
    case noProject
    case databaseUnavailable
    case corruptRow(String)
    case missingSymbol(String)
    case staleFile(String)
    case unreadableFile(String)

    package var errorDescription: String? {
        switch self {
        case .noProject:
            return "The code index needs a project path"
        case .databaseUnavailable:
            return "The main myCoder database is unavailable"
        case .corruptRow(let path):
            return "The code index row for \(path) is corrupt; re-index the project"
        case .missingSymbol(let id):
            return "No indexed symbol matches \(id)"
        case .staleFile(let path):
            return "\(path) changed or disappeared after indexing; search again before reading it"
        case .unreadableFile(let path):
            return "\(path) is not readable UTF-8 text"
        }
    }
}

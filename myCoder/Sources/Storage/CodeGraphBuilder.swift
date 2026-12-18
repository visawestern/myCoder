import Foundation
import MyCoderCore

package enum CodeGraphBuilder {

    /// - Input: извлечения по файлам.
    /// - Output: рёбра графа кода.
    /// - What: сортирует файлы, классифицирует тестовые пути один раз и строит связи.
    /// - Dependencies: `CodeIndexExtractor.isTestPath`, `CodeFileExtraction`, `CodeEdge`, `dedupe`.
    package static func build(files: [CodeFileExtraction]) -> [CodeEdge] {
        let files = files.sorted { $0.path < $1.path }
        let allSymbols = files.flatMap(\.symbols)
        // `isTestPath` parses/lowercases the path and builds arrays; calling it
        // once per edge made the graph rebuild the top cost of a preview
        // (live audit 2026-11-11). Classify every path exactly once.
        let testPaths = Set(files.lazy.map(\.path).filter { CodeIndexExtractor.isTestPath($0) })
        var byName: [String: [CodeSymbol]] = [:]
        for symbol in allSymbols {
            byName[symbol.name.lowercased(), default: []].append(symbol)
        }
        var symbolByID: [String: CodeSymbol] = [:]
        for symbol in allSymbols { symbolByID[symbol.id] = symbol }

        var edges: [CodeEdge] = []

        // declares
        for file in files {
            for symbol in file.symbols {
                edges.append(CodeEdge(
                    from: CodeNode.file(file.path),
                    to: symbol.id,
                    kind: .declares,
                    confidence: .exact
                ))
            }
        }

        // contains — direct parent only (smallest enclosing type).
        for file in files {
            let types = file.symbols.filter { $0.kind == "type" }
            for symbol in file.symbols {
                let parents = types.filter {
                    $0.id != symbol.id
                        && $0.startLine <= symbol.startLine
                        && symbol.endLine <= $0.endLine
                }.sorted {
                    let left = $0.endLine - $0.startLine
                    let right = $1.endLine - $1.startLine
                    if left != right { return left < right }
                    return $0.startLine < $1.startLine
                }
                guard let parent = parents.first else { continue }
                edges.append(CodeEdge(
                    from: parent.id,
                    to: symbol.id,
                    kind: .contains,
                    confidence: .exact
                ))
            }
        }

        // calls
        for file in files {
            for call in file.calls {
                let from = call.callerID ?? CodeNode.file(file.path)
                let candidates = byName[call.callee.lowercased()] ?? []
                let resolved: (String, CodeEdgeConfidence)
                if candidates.isEmpty {
                    resolved = ("unresolved:\(call.callee)", .unresolved)
                } else if candidates.count == 1 {
                    resolved = (candidates[0].id, .exact)
                } else {
                    let sameFile = candidates.filter { $0.path == file.path }
                    if sameFile.count == 1 {
                        resolved = (sameFile[0].id, .exact)
                    } else {
                        resolved = (candidates.sorted(by: symbolOrder)[0].id, .heuristic)
                    }
                }
                edges.append(CodeEdge(
                    from: from,
                    to: resolved.0,
                    kind: .calls,
                    confidence: resolved.1
                ))
            }
        }

        // imports
        let paths = Set(files.map(\.path))
        for file in files {
            for raw in file.imports {
                let resolution = resolveImport(raw.module, from: file.path, projectPaths: paths)
                guard let target = resolution.0 else { continue }
                edges.append(CodeEdge(
                    from: CodeNode.file(file.path),
                    to: CodeNode.file(target),
                    kind: .imports,
                    confidence: resolution.1
                ))
            }
        }

        // tests — exact when a test symbol really calls a production symbol.
        for edge in edges where edge.kind == .calls && edge.confidence != .unresolved {
            guard let target = symbolByID[edge.to], !testPaths.contains(target.path) else {
                continue
            }
            let fromPath = symbolByID[edge.from]?.path ?? CodeNode.filePath(of: edge.from)
            guard let fromPath, testPaths.contains(fromPath) else { continue }
            edges.append(CodeEdge(
                from: edge.from,
                to: edge.to,
                kind: .tests,
                confidence: .exact
            ))
        }

        // tests — heuristic from the `testFoo` naming convention. Only a
        // unique production symbol may receive it; an ambiguous name is not
        // guessed at.
        //
        // The old loop normalized every production name inside a filter that
        // ran once per test function: on myCoder itself that was millions of
        // lowercased/filtered string allocations per graph rebuild (live
        // audit 2026-11-11). Normalize each production name once instead.
        let production: [(symbol: CodeSymbol, normalized: String)] = allSymbols
            .filter { !testPaths.contains($0.path) }
            .map { ($0, normalizeName($0.name)) }
            .filter { $0.normalized.count >= 3 }
        var exactTestEdges = Set<String>()
        for edge in edges where edge.kind == .tests {
            exactTestEdges.insert("\(edge.from)\u{1}\(edge.to)")
        }
        for file in files where testPaths.contains(file.path) {
            for testSymbol in file.symbols where testSymbol.kind == "func" {
                guard let token = testToken(testSymbol.name) else { continue }
                var match: CodeSymbol?
                var ambiguous = false
                for candidate in production where token.contains(candidate.normalized) {
                    if match == nil {
                        match = candidate.symbol
                    } else {
                        ambiguous = true
                        break
                    }
                }
                guard !ambiguous, let target = match else { continue }
                guard !exactTestEdges.contains("\(testSymbol.id)\u{1}\(target.id)") else { continue }
                exactTestEdges.insert("\(testSymbol.id)\u{1}\(target.id)")
                edges.append(CodeEdge(
                    from: testSymbol.id,
                    to: target.id,
                    kind: .tests,
                    confidence: .heuristic
                ))
            }
        }

        return dedupe(edges)
    }

    /// Project-relative import resolution. `..` never escapes the project: a
    /// path that tries is treated as unresolved instead of linking outside it.
    /// - Input: `module` — String, `path` — String, `projectPaths` — Set<String>
    /// - Output: (String?, CodeEdgeConfidence)
    /// - What: Project-relative import resolution. `..` never escapes the project: a path that tries is treated as unresolved instead of linking outside it.
    /// - Dependencies: `CodeEdgeConfidence`
    package static func resolveImport(_ module: String,
                              from path: String,
                              projectPaths: Set<String>) -> (String?, CodeEdgeConfidence) {
        let module = module.trimmingCharacters(in: .whitespaces)
        guard !module.isEmpty else { return (nil, .unresolved) }
        let extensions = ["", ".swift", ".py", ".ts", ".tsx", ".js", ".mjs", ".cjs",
                          ".go", ".rs", ".java", ".c", ".h", ".cpp", ".hpp", ".rb",
                          "/__init__.py", "/index.ts", "/index.js"]

        if module.hasPrefix(".") {
            let base = (path as NSString).deletingLastPathComponent
            guard let joined = normalizeProjectPath(base.isEmpty ? module : "\(base)/\(module)") else {
                return (nil, .unresolved)
            }
            for suffix in extensions where projectPaths.contains(joined + suffix) {
                return (joined + suffix, .exact)
            }
            return (nil, .unresolved)
        }

        // Python/Java dotted modules: foo.bar → foo/bar.
        let dotted = module.replacingOccurrences(of: ".", with: "/")
        for suffix in extensions where projectPaths.contains(dotted + suffix) {
            return (dotted + suffix, .exact)
        }

        let last = module
            .split(whereSeparator: { $0 == "/" || $0 == "." || $0 == ":" })
            .last
            .map(String.init) ?? module
        guard !last.isEmpty else { return (nil, .unresolved) }
        let matches = projectPaths.filter {
            (($0 as NSString).lastPathComponent as NSString).deletingPathExtension == last
        }.sorted()
        if matches.count == 1 { return (matches[0], .exact) }
        if matches.count > 1 { return (matches[0], .heuristic) }
        return (nil, .unresolved)
    }

    /// Normalizes `a/./b/../c` to `a/c`, and refuses to return a path that
    /// climbs above the project root.
    /// - Input: `path` — String
    /// - Output: String?
    /// - What: Normalizes `a/./b/../c` to `a/c`, and refuses to return a path that climbs above the project root.
    /// - Dependencies: нет
    package static func normalizeProjectPath(_ path: String) -> String? {
        var stack: [String] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".":
                continue
            case "..":
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            default:
                stack.append(String(component))
            }
        }
        return stack.isEmpty ? nil : stack.joined(separator: "/")
    }

    /// - Input: имя символа.
    /// - Output: нормализованный тестовый токен или nil.
    /// - What: требует префикс test, длину > 4 и токен >= 3.
    /// - Dependencies: `normalizeName`.
    private static func testToken(_ name: String) -> String? {
        let lower = name.lowercased()
        guard lower.hasPrefix("test"), name.count > 4 else { return nil }
        let token = normalizeName(String(name.dropFirst(4)))
        return token.count >= 3 ? token : nil
    }

    /// - Input: имя.
    /// - Output: lowercase только из букв и цифр.
    /// - What: унификация для сравнения.
    /// - Dependencies: нет.
    private static func normalizeName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// - Input: два символа.
    /// - Output: true, если left должен идти раньше.
    /// - What: сортирует по path, startLine, name, kind.
    /// - Dependencies: `CodeSymbol`.
    private static func symbolOrder(_ left: CodeSymbol, _ right: CodeSymbol) -> Bool {
        if left.path != right.path { return left.path < right.path }
        if left.startLine != right.startLine { return left.startLine < right.startLine }
        if left.name != right.name { return left.name < right.name }
        return left.kind < right.kind
    }

    /// - Input: рёбра.
    /// - Output: по одному лучшему ребру на (from,to,kind).
    /// - What: оставляет ребро с максимальной confidence.
    /// - Dependencies: `CodeEdge`.
    private static func dedupe(_ edges: [CodeEdge]) -> [CodeEdge] {
        var best: [String: CodeEdge] = [:]
        for edge in edges {
            let key = "\(edge.from)|\(edge.to)|\(edge.kind.rawValue)"
            if let existing = best[key], existing.confidence.rank >= edge.confidence.rank {
                continue
            }
            best[key] = edge
        }
        return best.values.sorted {
            if $0.from != $1.from { return $0.from < $1.from }
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.to < $1.to
        }
    }
}

import Foundation
import MyCoderCore

/// Result of one `ensureIndexed` pass. `unchanged` is what makes the index
/// incremental observable: a second call with the same file records parses
/// nothing.
package struct CodeIndexSummary: Equatable, Sendable {
    package let parsed: Int
    package let unchanged: Int
    package let stale: Int
    package let counts: CodeIndexCounts

    package init(parsed: Int, unchanged: Int, stale: Int, counts: CodeIndexCounts) {
        self.parsed = parsed
        self.unchanged = unchanged
        self.stale = stale
        self.counts = counts
    }
}

package struct CodeNeighbor: Equatable, Sendable {
    package let edge: CodeEdgeKind
    /// true — the hit points at this node; false — this node points at the hit.
    package let isOutgoing: Bool
    package let confidence: CodeEdgeConfidence
    package let path: String
    /// "func" | "type" | "var" | "file"
    package let kind: String
    package let name: String
    package let startLine: Int?
    package let endLine: Int?

    package init(edge: CodeEdgeKind, isOutgoing: Bool, confidence: CodeEdgeConfidence, path: String, kind: String, name: String, startLine: Int? = nil, endLine: Int? = nil) {
        self.edge = edge
        self.isOutgoing = isOutgoing
        self.confidence = confidence
        self.path = path
        self.kind = kind
        self.name = name
        self.startLine = startLine
        self.endLine = endLine
    }
}

package struct CodeSearchHit: Equatable, Sendable {
    package let symbol: CodeSymbol
    package let neighbors: [CodeNeighbor]

    package init(symbol: CodeSymbol, neighbors: [CodeNeighbor]) {
        self.symbol = symbol
        self.neighbors = neighbors
    }
}

package struct CodeSymbolBody: Equatable, Sendable {
    package let symbol: CodeSymbol
    /// The exact lines, each prefixed with its 1-based number and a tab.
    package let text: String
    /// The on-disk hash that was checked before any line was returned.
    package let verifiedHash: String

    package init(symbol: CodeSymbol, text: String, verifiedHash: String) {
        self.symbol = symbol
        self.text = text
        self.verifiedHash = verifiedHash
    }
}

/// Orchestrates the graph: incremental indexing from the project file index,
/// search with graph neighbors, and `read_symbol` whose line numbers are
/// verified against the file on disk before they are shown.
package enum CodeIndexService {

    package static let maxNeighborsPerHit = 4

    // MARK: - Indexing

    /// Indexes the project from its persisted file index (scanning once when
    /// the project has never been indexed).
    @discardableResult
    /// - Input: `projectPath` — String
    /// - Output: CodeIndexSummary
    /// - What: Indexes the project from its persisted file index (scanning once when the project has never been indexed).
    /// - Dependencies: `CodeIndexSummary`, `PointContextIndexLogic.records`
    package static func ensureIndexed(projectPath: String) throws -> CodeIndexSummary {
        let records = PointContextIndexLogic.records(projectPath: projectPath)
        return try ensureIndexed(projectPath: projectPath, records: records)
    }

    @discardableResult
    /// - Input: путь проекта и записи индекса.
    /// - Output: сводка индекса.
    /// - What: открывает хранилище и индексирует записи.
    /// - Dependencies: `CodeIndexStore.open`, `index`.
    package static func ensureIndexed(projectPath: String,
                              records: [FileIndexRecord]) throws -> CodeIndexSummary {
        let store = try CodeIndexStore.open(projectPath: projectPath)
        return try index(store: store, projectPath: projectPath, records: records)
    }

    /// - Input: store, путь, записи.
    /// - Output: сводка индекса.
    /// - What: сравнивает состояния файлов и переиндексирует изменённые.
    /// - Dependencies: `CodeIndexStore`, `FileIndexRecord`.
    private static func index(store: CodeIndexStore,
                              projectPath: String,
                              records: [FileIndexRecord]) throws -> CodeIndexSummary {
        let existing = try store.fileStates()
        var parsed = 0
        var unchanged = 0
        var removedPaths: [String] = []
        var seen = Set<String>()

        for record in records.sorted(by: { $0.path < $1.path }) {
            // Binary/unreadable files cannot produce symbols. If one used to
            // be indexed, drop it instead of leaving old line numbers.
            guard let recordedText = record.searchableText, !recordedText.isEmpty else {
                if existing[record.path] != nil, !removedPaths.contains(record.path) {
                    removedPaths.append(record.path)
                }
                continue
            }
            seen.insert(record.path)

            if let state = existing[record.path], !state.isStale,
               state.hash == record.hash, state.size == record.size {
                unchanged += 1
                if state.mtime != record.lastModified {
                    // Same bytes, new timestamp: refresh without re-parsing.
                    try store.touch(path: record.path, mtime: record.lastModified)
                }
                continue
            }

            // The persisted file index can lag behind the disk (the watcher
            // runs asynchronously). When a file has to be parsed anyway, read
            // the real bytes so the stored hash matches what `read_symbol`
            // will verify — otherwise a stale snapshot would resurrect old
            // line numbers on every re-index.
            let disk = diskContent(projectPath: projectPath, path: record.path)
            let text = disk?.text ?? recordedText
            let hash = disk?.hash ?? record.hash
            let size = disk?.size ?? record.size
            let mtime = disk?.mtime ?? record.lastModified

            let extraction = CodeIndexExtractor.extract(
                path: record.path,
                text: text,
                language: record.language
            )
            try store.write(extraction, hash: hash, size: size, mtime: mtime)
            parsed += 1
        }

        // Files gone from the project are removed, stale or not: a stale row
        // for a deleted file never got re-parsed, so it stayed stale and
        // made every search re-index (audit 2026-12-11, F50).
        for path in existing.keys where !seen.contains(path) {
            if !removedPaths.contains(path) { removedPaths.append(path) }
        }
        try store.remove(paths: removedPaths)

        let before = try store.counts()
        if parsed > 0 || !removedPaths.isEmpty || before.edges == 0 {
            let active = try store.allActiveExtractions()
            // Unresolved candidates never enter the database, so they cannot
            // leak into search, neighbors or evidence.
            let edges = CodeGraphBuilder.build(files: active)
                .filter { $0.confidence != .unresolved }
            try store.replaceEdges(edges)
        }

        return CodeIndexSummary(
            parsed: parsed,
            unchanged: unchanged,
            stale: removedPaths.count,
            counts: try store.counts()
        )
    }

    /// Current on-disk bytes for a file the graph is about to parse. Returns
    /// nil for unsafe paths, binaries and files over the indexing cap, so the
    /// caller falls back to the persisted snapshot.
    /// - Input: `projectPath` — String, `path` — String
    /// - Output: (text: String, hash: String, size: Int, mtime: Double)?
    /// - What: Current on-disk bytes for a file the graph is about to parse. Returns nil for unsafe paths, binaries and files over the indexing cap, so the caller falls back to the persisted snapshot.
    /// - Dependencies: `ProjectFileIndexLogic.defaultMaxFileSize`, `ProjectFileIndexLogic.defaultSearchableTextMaxBytes`, `ProjectFileScanner.hash`
    private static func diskContent(projectPath: String,
                                    path: String) -> (text: String, hash: String, size: Int, mtime: Double)? {
        guard !projectPath.isEmpty,
              !path.hasPrefix("/"),
              !path.split(separator: "/").contains("..") else { return nil }
        let url = URL(fileURLWithPath: projectPath).appendingPathComponent(path)
        // A deleted file is not an error: the caller falls back to the snapshot.
        guard FileManager.default.fileExists(atPath: url.path),
              let data = AppLog.attempt("Read \(path) for the code graph", { try Data(contentsOf: url) }),
              data.count <= ProjectFileIndexLogic.defaultMaxFileSize,
              !data.contains(0) else { return nil }
        let prefix = data.prefix(ProjectFileIndexLogic.defaultSearchableTextMaxBytes)
        guard let text = String(data: prefix, encoding: .utf8) else { return nil }
        // The mtime is only a hint next to the content hash.
        let mtime = AppLog.attempt("Read mtime of \(path)") {
            try url.resourceValues(forKeys: [.contentModificationDateKey])
        }?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return (text, ProjectFileScanner.hash(of: data), data.count, mtime)
    }

    // MARK: - Search

    /// - Input: путь, запрос, лимит, записи.
    /// - Output: найденные символы.
    /// - What: открывает store и ищет по индексу, при необходимости индексируя.
    /// - Dependencies: `CodeIndexStore`, `CodeSearchHit`.
    package static func search(projectPath: String,
                       query: String,
                       limit: Int = 8,
                       records: [FileIndexRecord]? = nil) throws -> [CodeSearchHit] {
        let store = try CodeIndexStore.open(projectPath: projectPath)
        let fileRecords = records ?? PointContextIndexLogic.records(projectPath: projectPath)
        return try search(store: store, projectPath: projectPath, query: query, limit: limit, records: fileRecords)
    }

    /// - Input: opened store, project path, query, result limit and file records.
    /// - Output: matching symbols and graph neighbors.
    /// - What: searches the store and rebuilds the graph only when needed.
    /// - Dependencies: `CodeIndexStore`, `CodeIndexFreshness`.
    static func search(store: CodeIndexStore,
                       projectPath: String,
                       query: String,
                       limit: Int = 8,
                       records fileRecords: [FileIndexRecord]) throws -> [CodeSearchHit] {
        // Search is read-only for a fresh cache, including files with no
        // declarations. The file-state comparison also handles first use:
        // a text candidate missing from an empty cache requires indexing, but
        // an empty list of candidates does not. Stale rows still need repair
        // even if the recorded hashes match. Failed reads are not a warm cache.
        let counts = try store.counts()
        if try counts.staleFiles > 0
            || CodeIndexFreshness.needsReindex(states: store.fileStates(), records: fileRecords) {
            _ = try index(store: store, projectPath: projectPath, records: fileRecords)
        }

        return try searchSnapshot(store: store, query: query, limit: limit)
    }

    /// - Input: existing owner-bound store inside the caller's read transaction, verified records and queries.
    /// - Output: actual matches, or nil for missing/stale graph coverage.
    /// - What: check the exact text-file state and search without any maintenance or graph writes.
    /// - Dependencies: CodeIndexFreshness, CodeIndexStore.
    static func searchExisting(store: CodeIndexStore, records: [FileIndexRecord],
                               query: String, focusQuery: String, limit: Int) throws -> [CodeSearchHit]? {
        let states = try store.fileStates()
        let counts = try store.counts()
        let textRecords = records.filter { !($0.searchableText ?? "").isEmpty }
        // String equality is canonical Unicode equality. SQLite file keys
        // are binary: an NFD/NFC collision must never attest the wrong row.
        let stateBytes = Dictionary(uniqueKeysWithValues: states.values.map { (Data($0.path.utf8), $0) })
        let wanted = Set(textRecords.map { Data($0.path.utf8) })
        guard counts.staleFiles == 0, counts.files == states.count,
              wanted.count == textRecords.count, Set(stateBytes.keys) == wanted,
              textRecords.allSatisfy({ record in
                  guard let state = stateBytes[Data(record.path.utf8)], !state.isStale else { return false }
                  return state.hash.utf8.elementsEqual(record.hash.utf8) && state.size == record.size
              }) else { return nil }
        let matching = try searchSnapshot(store: store, query: query, limit: limit)
        if matching.isEmpty, !focusQuery.isEmpty {
            return try searchSnapshot(store: store, query: focusQuery, limit: limit)
        }
        return matching
    }

    /// - Input: existing store, query and result limit.
    /// - Output: graph rows and their real neighbours from that store.
    /// - What: shared read phase, with no indexing or schema operations.
    /// - Dependencies: CodeIndexStore.
    private static func searchSnapshot(store: CodeIndexStore, query: String,
                                       limit: Int) throws -> [CodeSearchHit] {
        let symbols = try store.search(query: query, limit: limit)
        guard !symbols.isEmpty else { return [] }

        let ids = symbols.map(\.id)
        let edges = try store.edges(touching: ids)
        let otherIDs = Array(Set(edges.flatMap { [$0.from, $0.to] }).subtracting(ids))
        // A neighbor may itself be one of the hits (`reload` calls `load` and
        // both are returned by the same query). Those symbols are already
        // loaded, so they must be added to the lookup instead of being
        // subtracted away — otherwise the graph silently hides the strongest
        // relation between two hits.
        var known = try store.symbols(ids: otherIDs)
        for symbol in symbols { known[symbol.id] = symbol }

        return symbols.map { symbol in
            var neighbors: [CodeNeighbor] = []
            for edge in edges where edge.from == symbol.id || edge.to == symbol.id {
                let isOutgoing = edge.from == symbol.id
                let otherID = isOutgoing ? edge.to : edge.from
                if let other = known[otherID] {
                    neighbors.append(CodeNeighbor(
                        edge: edge.kind,
                        isOutgoing: isOutgoing,
                        confidence: edge.confidence,
                        path: other.path,
                        kind: other.kind,
                        name: other.name,
                        startLine: other.startLine,
                        endLine: other.endLine
                    ))
                } else if let path = CodeNode.filePath(of: otherID) {
                    neighbors.append(CodeNeighbor(
                        edge: edge.kind,
                        isOutgoing: isOutgoing,
                        confidence: edge.confidence,
                        path: path,
                        kind: "file",
                        name: (path as NSString).lastPathComponent,
                        startLine: nil,
                        endLine: nil
                    ))
                }
            }
            neighbors.sort {
                let left = neighborPriority($0)
                let right = neighborPriority($1)
                if left != right { return left < right }
                if $0.path != $1.path { return $0.path < $1.path }
                return ($0.startLine ?? 0) < ($1.startLine ?? 0)
            }
            return CodeSearchHit(
                symbol: symbol,
                neighbors: Array(neighbors.prefix(maxNeighborsPerHit))
            )
        }
    }

    /// What a reader needs first: who uses this symbol, where it is declared,
    /// what contains it, what it calls, what tests it. Alphabetical edge order
    /// would put `calls` before `declares` by accident, not by usefulness.
    /// - Input: `neighbor` — CodeNeighbor
    /// - Output: Int
    /// - What: would put `calls` before `declares` by accident, not by usefulness.
    /// - Dependencies: `CodeNeighbor`
    private static func neighborPriority(_ neighbor: CodeNeighbor) -> Int {
        switch (neighbor.edge, neighbor.isOutgoing) {
        case (.calls, false): return 0
        case (.declares, _): return 1
        case (.contains, _): return 2
        case (.calls, true): return 3
        case (.tests, _): return 4
        case (.imports, _): return 5
        }
    }

    // MARK: - Read symbol

    /// Returns the exact body that was indexed. The on-disk hash is checked
    /// first: if the file changed, no potentially wrong line numbers are
    /// returned — the file is marked stale and the caller must search again.
    /// - Input: `projectPath` — String, `id` — String
    /// - Output: CodeSymbolBody
    /// - What: Returns the exact body that was indexed. The on-disk hash is checked first: if the file changed, no potentially wrong line numbers are returned — the file is marked stale and the caller must search again.
    /// - Dependencies: `CodeSymbolBody`, `CodeIndexStore.open`, `CodeIndexError.missingSymbol`
    package static func readSymbol(projectPath: String, id: String) throws -> CodeSymbolBody {
        let store = try CodeIndexStore.open(projectPath: projectPath)
        guard let state = try store.fileStateForSymbol(id: id) else {
            throw CodeIndexError.missingSymbol(id)
        }
        return try read(store: store, projectPath: projectPath, symbol: state.0, state: state.1)
    }

    /// `read_symbol` also accepts path + name, because a model may remember a
    /// file from a previous turn instead of the opaque id.
    /// - Input: `projectPath` — String, `path` — String, `name` — String, `line` — Int?
    /// - Output: CodeSymbolBody
    /// - What: `read_symbol` also accepts path + name, because a model may remember a file from a previous turn instead of the opaque id.
    /// - Dependencies: `CodeSymbolBody`, `CodeIndexStore.open`, `PointContextIndexLogic.records`, `CodeIndexError.missingSymbol`, `CodeSymbol`
    package static func readSymbol(projectPath: String,
                           path: String,
                           name: String,
                           line: Int? = nil) throws -> CodeSymbolBody {
        let store = try CodeIndexStore.open(projectPath: projectPath)
        _ = try index(store: store, projectPath: projectPath, records: PointContextIndexLogic.records(projectPath: projectPath))
        let symbols = try store.symbols(path: path)
        let named = symbols.filter { $0.name == name || $0.name.lowercased() == name.lowercased() }
        guard !named.isEmpty else { throw CodeIndexError.missingSymbol("\(path)#\(name)") }
        let symbol: CodeSymbol
        if let line {
            symbol = named.min {
                abs($0.startLine - line) < abs($1.startLine - line)
            } ?? named[0]
        } else if named.count == 1 {
            symbol = named[0]
        } else {
            // Several declarations with the same name: pick the first and let
            // the caller see its exact range instead of guessing silently.
            symbol = named[0]
        }
        guard let state = try store.fileState(path: symbol.path) else {
            throw CodeIndexError.missingSymbol("\(path)#\(name)")
        }
        return try read(store: store, projectPath: projectPath, symbol: symbol, state: state)
    }

    /// - Input: store, путь, символ, состояние файла.
    /// - Output: тело символа.
    /// - What: отвергает устаревший файл и читает тело.
    /// - Dependencies: `CodeIndexError`, `CodeSymbolBody`.
    private static func read(store: CodeIndexStore,
                             projectPath: String,
                             symbol: CodeSymbol,
                             state: CodeIndexFileState) throws -> CodeSymbolBody {
        guard !state.isStale else { throw CodeIndexError.staleFile(symbol.path) }
        guard !symbol.path.hasPrefix("/"),
              !symbol.path.split(separator: "/").contains("..") else {
            throw CodeIndexError.staleFile(symbol.path)
        }
        let url = URL(fileURLWithPath: projectPath).appendingPathComponent(symbol.path)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            // An unreadable file is reported to the caller as stale.
            AppLog.attempt("Mark \(symbol.path) stale in the code index") {
                try store.markStale(paths: [symbol.path])
            }
            throw CodeIndexError.staleFile(symbol.path)
        }
        let hash = ProjectFileScanner.hash(of: data)
        guard hash == state.hash else {
            AppLog.attempt("Mark \(symbol.path) stale in the code index") {
                try store.markStale(paths: [symbol.path])
            }
            throw CodeIndexError.staleFile(symbol.path)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CodeIndexError.unreadableFile(symbol.path)
        }
        let lines = text.components(separatedBy: "\n")
        guard symbol.startLine >= 1, symbol.startLine <= lines.count else {
            AppLog.attempt("Mark \(symbol.path) stale in the code index") {
                try store.markStale(paths: [symbol.path])
            }
            throw CodeIndexError.staleFile(symbol.path)
        }
        let end = min(max(symbol.endLine, symbol.startLine), lines.count)
        let body = (symbol.startLine...end)
            .map { "\($0)\t\(lines[$0 - 1])" }
            .joined(separator: "\n")
        return CodeSymbolBody(symbol: symbol, text: body, verifiedHash: hash)
    }

    // MARK: - Text for the model

    /// - Input: запрос и находки.
    /// - Output: текст для модели.
    /// - What: пустой результат даёт сообщение, иначе нумерует находки.
    /// - Dependencies: `CodeSearchHit`.
    package static func renderSearch(query: String, hits: [CodeSearchHit]) -> String {
        guard !hits.isEmpty else {
            return "code_search \"\(query)\": no indexed symbol matched"
        }
        var lines = ["code_search \"\(query)\": \(hits.count) match(es)"]
        for (index, hit) in hits.enumerated() {
            let symbol = hit.symbol
            lines.append("\(index + 1). \(symbol.path):\(symbol.startLine)-\(symbol.endLine) \(symbol.kind) \(symbol.name)")
            lines.append("   id: \(symbol.id)")
            for neighbor in hit.neighbors {
                let arrow = neighbor.isOutgoing ? "->" : "<-"
                let range = neighbor.startLine.map { ":\($0)-\(neighbor.endLine ?? $0)" } ?? ""
                let label = neighbor.kind == "file"
                    ? "\(neighbor.path) (file)"
                    : "\(neighbor.path)\(range) \(neighbor.kind) \(neighbor.name)"
                lines.append("   \(neighbor.edge.rawValue) \(arrow) \(label) [\(neighbor.confidence.rawValue)]")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: тело символа.
    /// - Output: markdown-блок с id, местом и текстом.
    /// - What: добавляет пометку hash verified.
    /// - Dependencies: `CodeSymbolBody`.
    package static func renderSymbol(_ body: CodeSymbolBody) -> String {
        let symbol = body.symbol
        return """
        \(symbol.id) (\(symbol.path):\(symbol.startLine)-\(symbol.endLine), hash verified)
        \(body.text)
        """
    }
}

/// F3: дешёвая проверка, отстал ли граф кода от файлового индекса.
package enum CodeIndexFreshness {
    /// - Input: состояния файлов графа и записи файлового индекса.
    /// - Output: true — граф отстал и нужен инкрементальный проход.
    /// - What: новый текстовый файл, изменённый хэш или удалённый файл.
    ///   Сравнение по словарю, без чтения диска.
    /// - Dependencies: нет.
    package static func needsReindex(states: [String: CodeIndexFileState],
                             records: [FileIndexRecord]) -> Bool {
        var seen = Set<String>()
        for record in records {
            guard let text = record.searchableText, !text.isEmpty else { continue }
            seen.insert(record.path)
            guard let state = states[record.path] else { return true }
            if state.hash != record.hash || state.size != record.size { return true }
        }
        // Пустой файловый индекс — не повод стирать граф: это сбой/старт
        // индекса, а не удаление всех файлов проекта.
        guard !seen.isEmpty else { return false }
        return states.keys.contains { !seen.contains($0) }
    }
}


import Foundation
import MyCoderStorageTestSupport
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Интеграционное покрытие `CodeIndexStore`: запись извлечений, состояния
/// файлов, символы/рёбра, поиск и касания рёбер, пометка stale.
///
/// Входы: временной проект (своя БД индекса), настоящие извлечения с
/// символами, импортами и вызовами.
/// Выходы: проверенные чтения после записи и поведение на неизвестных id.
@Suite("CodeIndexStore — запись и чтение индекса", .serialized)
struct CodeIndexStoreTests {

    private func makeStore(_ label: String = #function) throws -> (store: CodeIndexStore, path: String) {
        let root = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mycoder-index-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try CodeIndexStore.open(projectPath: root.path)
        return (store, root.path)
    }

    private func extraction() -> CodeFileExtraction {
        CodeFileExtraction(
            path: "Sources/App/Service.swift",
            language: "swift",
            symbols: [
                CodeSymbol(path: "Sources/App/Service.swift", name: "run", kind: "func",
                           startLine: 10, endLine: 20),
                CodeSymbol(path: "Sources/App/Service.swift", name: "Service", kind: "type",
                           startLine: 3, endLine: 30)
            ],
            imports: [CodeRawImport(module: "Foundation", line: 1)],
            calls: [CodeRawCall(callerID: nil, callee: "prepare", line: 12),
                    CodeRawCall(callerID: nil, callee: "finish", line: 18)]
        )
    }

    @Test("write/fileStates/fileState/symbols: запись и чтения")
    func writeAndRead() throws {
        let (store, path) = try makeStore("write-read")
        defer { try? FileManager.default.removeItem(atPath: path) }

        try store.write(extraction(), hash: "hash-1", size: 512, mtime: 1700000000)

        let states = try store.fileStates()
        #expect(states.count == 1)
        let state = try #require(states["Sources/App/Service.swift"])
        #expect(state.language == "swift")
        #expect(state.hash == "hash-1")
        #expect(state.size == 512)
        #expect(state.mtime == 1700000000)
        #expect(!state.isStale)

        let single = try store.fileState(path: "Sources/App/Service.swift")
        #expect(single?.hash == "hash-1")
        #expect(try store.fileState(path: "nope.swift") == nil)

        let symbols = try store.symbols(path: "Sources/App/Service.swift")
        #expect(symbols.map(\.name).sorted() == ["Service", "run"])
        #expect(symbols.first { $0.name == "run" }?.startLine == 10)
    }

    @Test("Повторная запись того же пути заменяет данные")
    func rewriteReplaces() throws {
        let (store, path) = try makeStore("rewrite")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let file = "a.swift"
        func writeOnce(_ name: String, _ hash: String) throws {
            try store.write(CodeFileExtraction(
                path: file, language: "swift",
                symbols: [CodeSymbol(path: file, name: name, kind: "func",
                                     startLine: 1, endLine: 2)],
                imports: [], calls: []), hash: hash, size: 1, mtime: 1)
        }
        try writeOnce("first", "h1")
        try writeOnce("second", "h2")

        #expect(try store.fileState(path: file)?.hash == "h2")
        #expect(try store.symbols(path: file).map(\.name) == ["second"])
        #expect(try store.fileStates().count == 1)
    }

    @Test("markStale/touch: статусы active ↔ stale")
    func staleAndTouch() throws {
        let (store, path) = try makeStore("stale")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try store.write(CodeFileExtraction(
            path: "a.swift", language: "swift", symbols: [], imports: [], calls: []),
            hash: "h", size: 1, mtime: 1)

        try store.markStale(paths: ["a.swift"])
        #expect(try store.fileState(path: "a.swift")?.isStale == true)

        // touch возвращает файл в active и обновляет mtime.
        try store.touch(path: "a.swift", mtime: 1700000500)
        let touched = try store.fileState(path: "a.swift")
        #expect(touched?.isStale == false)
        #expect(touched?.mtime == 1700000500)

        // Пустой список — no-op.
        try store.markStale(paths: [])
        #expect(try store.fileState(path: "a.swift")?.isStale == false)
    }

    @Test("allActiveExtractions/allActiveSymbols: только активные файлы")
    func activeCollections() throws {
        let (store, path) = try makeStore("active")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try store.write(extraction(), hash: "h1", size: 1, mtime: 1)
        try store.write(CodeFileExtraction(
            path: "Sources/App/Other.swift", language: "swift",
            symbols: [CodeSymbol(path: "Sources/App/Other.swift", name: "helper",
                                 kind: "func", startLine: 5, endLine: 6)],
            imports: [], calls: []), hash: "h2", size: 1, mtime: 1)
        try store.markStale(paths: ["Sources/App/Other.swift"])

        let extractions = try store.allActiveExtractions()
        #expect(extractions.map(\.path) == ["Sources/App/Service.swift"])

        let symbols = try store.allActiveSymbols()
        #expect(symbols.map(\.name).sorted() == ["Service", "run"])
    }

    @Test("symbol(id)/symbols(ids): словарь по идентификаторам")
    func symbolsByIds() throws {
        let (store, path) = try makeStore("by-id")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try store.write(extraction(), hash: "h", size: 1, mtime: 1)

        let runID = CodeSymbol.makeID(path: "Sources/App/Service.swift", kind: "func",
                                      name: "run", startLine: 10)
        let found = try store.symbol(id: runID)
        #expect(found?.name == "run")
        #expect(try store.symbol(id: "symbol:missing") == nil)

        let several = try store.symbols(ids: [runID, "symbol:missing"])
        #expect(several.count == 1)
        #expect(several[runID]?.kind == "func")
    }

    @Test("search(query): по имени и по пути")
    func searchSymbols() throws {
        let (store, path) = try makeStore("search")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try store.write(extraction(), hash: "h", size: 1, mtime: 1)

        let byName = try store.search(query: "run")
        #expect(byName.contains { $0.name == "run" })

        let byPath = try store.search(query: "Service.swift")
        #expect(byPath.contains { $0.name == "Service" })

        #expect(try store.search(query: "definitely-absent").isEmpty)
    }

    @Test("counts: файлы, символы и stale")
    func counts() throws {
        let (store, path) = try makeStore("counts")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try store.write(extraction(), hash: "h", size: 1, mtime: 1)
        let counts = try store.counts()
        #expect(counts.files == 1)
        #expect(counts.symbols == 2)
        #expect(counts.staleFiles == 0)
    }

    @Test("CodeIndexError: описание ошибки")
    func errorDescription() {
        #expect(CodeIndexError.corruptRow("a.swift").errorDescription?.contains("a.swift") == true)
        #expect(CodeIndexError.noProject.errorDescription?.contains("project path") == true)
        #expect(CodeIndexError.staleFile("a.swift").errorDescription?.contains("a.swift") == true)
        #expect(CodeIndexError.unreadableFile("a.swift").errorDescription?.contains("UTF-8") == true)
        #expect(CodeIndexError.missingSymbol("sym").errorDescription?.contains("sym") == true)
    }

    @Test("CodeIndexQuery: токенизация отбрасывает стоп-слова и повторы")
    func queryTerms() {
        #expect(CodeIndexQuery.terms("The quick brown fox and the QUICK brown") == ["quick", "brown", "fox"])
        #expect(CodeIndexQuery.terms("my_func name") == ["my_func", "name"])
        #expect(CodeIndexQuery.terms("a i") == [])
    }

    @Test("CodeIndexQuery: ранг точного имени выше префикса и пути")
    func queryScoring() {
        func symbol(_ name: String, _ kind: String = "func", _ path: String = "Sources/A.swift") -> CodeSymbol {
            CodeSymbol(path: path, name: name, kind: kind, startLine: 1, endLine: 2)
        }
        #expect(CodeIndexQuery.score(symbol("parse"), terms: ["parse"]) == 9)
        #expect(CodeIndexQuery.score(symbol("parser"), terms: ["parse"]) == 6)
        #expect(CodeIndexQuery.score(symbol("reparse"), terms: ["parse"]) == 4)
        #expect(CodeIndexQuery.score(symbol("other", "var", "Sources/parse.swift"), terms: ["parse"]) == 1)
        #expect(CodeIndexQuery.score(symbol("parse", "type"), terms: ["parse"]) == 10)
        // A function always gets +1 even when no term matches; a var gets 0.
        #expect(CodeIndexQuery.score(symbol("other"), terms: ["none"]) == 1)
        #expect(CodeIndexQuery.score(symbol("other", "var"), terms: ["none"]) == 0)
    }
}
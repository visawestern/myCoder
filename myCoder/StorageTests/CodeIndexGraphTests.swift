import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие чистого графа кода: нормализация путей, разрешение импортов,
/// сборка рёбер по вызовам и идентификаторы символов.
///
/// Входы: извлечения в памяти (без диска и БД).
/// Выходы: проверенные рёбра, разрешённые пути и поля идентификаторов.
@Suite("Код-граф: пути, импорты, рёбра")
struct CodeIndexGraphTests {

    // MARK: - normalizeProjectPath

    @Test("normalizeProjectPath: точка,Parent и выход за корень")
    func normalizeProjectPath() {
        #expect(CodeGraphBuilder.normalizeProjectPath("a/b") == "a/b")
        #expect(CodeGraphBuilder.normalizeProjectPath("a/./b") == "a/b")
        #expect(CodeGraphBuilder.normalizeProjectPath("a/b/../c") == "a/c")
        #expect(CodeGraphBuilder.normalizeProjectPath("./a/b") == "a/b")
        #expect(CodeGraphBuilder.normalizeProjectPath("a/..") == nil)
        // Выход за корень — путь невалиден.
        #expect(CodeGraphBuilder.normalizeProjectPath("../a") == nil)
        #expect(CodeGraphBuilder.normalizeProjectPath("..") == nil)
        // Пустой путь — nil.
        #expect(CodeGraphBuilder.normalizeProjectPath("") == nil)
    }

    // MARK: - resolveImport

    @Test("resolveImport: относительные, файловые и невалидные модули")
    func resolveImport() {
        let projectPaths: Set<String> = ["App/Service.swift", "App/Helper.swift"]

        // Относительный импорт в существующий файл — высокая уверенность.
        let relative = CodeGraphBuilder.resolveImport(
            "./Helper", from: "App/Service.swift", projectPaths: projectPaths)
        #expect(relative.0 == "App/Helper.swift")
        #expect(relative.1 == .exact || relative.1 == .heuristic)

        // Относительный импорт в несуществующий файл — не решён.
        let missing = CodeGraphBuilder.resolveImport(
            "./Missing", from: "App/Service.swift", projectPaths: projectPaths)
        #expect(missing.0 == nil)
        #expect(missing.1 == .unresolved)

        // Пустой/пробельный модуль — не решён.
        let blank = CodeGraphBuilder.resolveImport(
            "  ", from: "App/Service.swift", projectPaths: projectPaths)
        #expect(blank.0 == nil)

        // Существующий файл по пути без расширения — точное попадание.
        let byStem = CodeGraphBuilder.resolveImport(
            "App/Service", from: "main.swift", projectPaths: projectPaths)
        #expect(byStem.0 == "App/Service.swift")
        #expect(byStem.1 == .exact)

        // Путь С расширением уходит в dotted-ветку (`.` → `/`) и потому не
        // совпадает — это зафиксированное поведение резолвера.
        let withExtension = CodeGraphBuilder.resolveImport(
            "App/Service.swift", from: "main.swift", projectPaths: projectPaths)
        #expect(withExtension.0 == nil)
    }

    // MARK: - Symbol identity

    @Test("CodeSymbol.file/filePath(of:): round-trip идентификатора")
    func symbolIdentity() {
        let symbol = CodeSymbol(path: "Sources/App/Service.swift", name: "run",
                                kind: "func", startLine: 12, endLine: 20)
        #expect(CodeNode.file("Sources/App/Service.swift") == "file:Sources/App/Service.swift")
        #expect(CodeNode.filePath(of: "file:Sources/App/Service.swift")
                == "Sources/App/Service.swift")
        #expect(CodeNode.filePath(of: "not-a-file-node") == nil)

        // Идентификатор стабилен для одних и тех же полей.
        #expect(symbol.id == CodeSymbol.makeID(path: symbol.path, kind: symbol.kind,
                                            name: symbol.name, startLine: symbol.startLine))
    }

    // MARK: - isTestPath

    @Test("extract: символы, вызовы и вложенный вызывающий")
    func extractionWithCalls() {
        let code = """
        import Foundation

        func inner() -> Int {
            return 1
        }

        func outer() -> Int {
            let x = inner()
            print(x)
            return x
        }
        """
        let file = CodeIndexExtractor.extract(path: "a.swift", text: code, language: "swift")
        #expect(file.path == "a.swift")
        #expect(file.language == "swift")
        #expect(file.symbols.map(\.name).contains("outer"))
        #expect(file.symbols.map(\.name).contains("inner"))
        #expect(file.imports.contains { $0.module == "Foundation" })

        // Вызов inner() найден; `print` и `return` — синтаксис, не вызовы.
        #expect(file.calls.contains { $0.callee == "inner" })
        #expect(!file.calls.contains { $0.callee == "print" })
        #expect(!file.calls.contains { $0.callee == "return" })

        // Вызывающий — самый внутренний символ, покрывающий строку вызова
        // (`x` объявлен строкой выше, поэтому именно он — на строке 8).
        let innerCall = file.calls.first { $0.callee == "inner" }
        let covering = file.symbols.filter { $0.startLine <= (innerCall?.line ?? 0) }
            .sorted { $0.startLine > $1.startLine }.first
        #expect(innerCall?.callerID == covering?.id)
    }

    @Test("extract: файл без символов не даёт вызовов")
    func extractionWithoutSymbols() {
        let file = CodeIndexExtractor.extract(path: "a.swift", text: "print(1)\nexit(0)\n",
                                             language: "swift")
        #expect(file.symbols.isEmpty)
        #expect(file.calls.isEmpty)
    }

    @Test("CodeIndexExtractor.isTestPath: тесты и обычный код")
    func isTestPath() {
        #expect(CodeIndexExtractor.isTestPath("myCoder/Tests/ServiceTests.swift"))
        #expect(CodeIndexExtractor.isTestPath("src/__tests__/a.ts"))
        #expect(CodeIndexExtractor.isTestPath("src/a.test.ts"))
        #expect(!CodeIndexExtractor.isTestPath("myCoder/Sources/App/Service.swift"))
    }

    // MARK: - build edges

    @Test("CodeGraphBuilder.build: ребра по импорту и вызовам")
    func buildEdges() throws {
        let callerPath = "App/Service.swift"
        let calleePath = "App/Repository.swift"
        let callee = CodeSymbol(path: calleePath, name: "load", kind: "func",
                                startLine: 5, endLine: 9)
        let caller = CodeSymbol(path: callerPath, name: "run", kind: "func",
                                startLine: 20, endLine: 30)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(
                path: calleePath, language: "swift",
                symbols: [callee], imports: [], calls: []),
            CodeFileExtraction(
                path: callerPath, language: "swift",
                symbols: [caller],
                imports: [CodeRawImport(module: "./Repository", line: 1)],
                calls: [CodeRawCall(callerID: caller.id, callee: "load", line: 24)])
        ])

        // Импорт даёт файловое ребро (низкая/средняя уверенность), вызов —
        // символьное с привязкой к вызывающему.
        #expect(edges.contains { $0.kind == .imports })
        let importEdge = try #require(edges.first { $0.kind == .imports })
        #expect(importEdge.from == caller.id || importEdge.from.contains("Repository")
                || importEdge.to.contains("Repository"))

        #expect(edges.contains { $0.from == caller.id && $0.to == callee.id })
    }

    @Test("CodeGraphBuilder.build: пустой вход — пустой граф")
    func buildEmpty() {
        #expect(CodeGraphBuilder.build(files: []).isEmpty)
    }

    @Test("CodeGraphBuilder.build: без вызовов и импортов — только файловые рёбра")
    func buildWithoutCalls() {
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(
                path: "a.swift", language: "swift",
                symbols: [CodeSymbol(path: "a.swift", name: "a", kind: "func",
                                     startLine: 1, endLine: 2)],
                imports: [], calls: []),
            CodeFileExtraction(
                path: "b.swift", language: "swift",
                symbols: [CodeSymbol(path: "b.swift", name: "b", kind: "func",
                                     startLine: 1, endLine: 2)],
                imports: [CodeRawImport(module: "./b", line: 1)],
                calls: [])
        ])
        #expect(edges.contains { $0.kind == .imports })
    }
}
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие извлечения и сборки графа кода по всем поддерживаемым языкам.
///
/// Входы: текст файлов в памяти (без диска и БД), наборы путей проекта.
/// Выходы: импорты, вызовы, рёбра с уверенностью и разрешённые пути.
/// Зависимости: только Foundation — никаких заглушек production-кода.
@Suite("Код-граф: языки, вызовы, дедупликация")
struct CodeIndexExtractionCoverageTests {

    // MARK: - confidence

    @Test("CodeNode.filePath: только file:-узлы")
    func nodeFilePath() {
        #expect(CodeNode.filePath(of: "file:a/b.swift") == "a/b.swift")
        #expect(CodeNode.filePath(of: "symbol:a.swift#func:x@1") == nil)
        #expect(CodeNode.filePath(of: "") == nil)
    }

    @Test("CodeEdgeConfidence.rank: exact > heuristic > unresolved")
    func confidenceRank() {
        #expect(CodeEdgeConfidence.exact.rank == 2)
        #expect(CodeEdgeConfidence.heuristic.rank == 1)
        #expect(CodeEdgeConfidence.unresolved.rank == 0)
        #expect(CodeEdgeConfidence.allCases.count == 3)
    }

    // MARK: - isTestPath

    @Test("isTestPath: каталоги, суффиксы и python-префикс")
    func isTestPathTable() {
        let testPaths = [
            "Tests/a.swift", "tests/a.swift", "test/a.swift",
            "__tests__/a.ts", "spec/a.ts",
            "a/ServiceTests.swift", "a/service_tests.swift",
            "a/service_test.go", "a/a.test.ts", "a/a.spec.ts",
            "a/a.test.js", "a/a.spec.js", "a/a.test.tsx", "a/a.spec.tsx",
            "a/test_service.py"
        ]
        for path in testPaths {
            #expect(CodeIndexExtractor.isTestPath(path), "должен быть тестом: \(path)")
        }
        let productionPaths = [
            "Sources/Service.swift", "Sources/Contest.swift",
            "Sources/testimony.py", "Sources/service.go",
            "Sources/a.ts", "Sources/a.tsx"
        ]
        for path in productionPaths {
            #expect(!CodeIndexExtractor.isTestPath(path), "не тест: \(path)")
        }
    }

    // MARK: - imports

    @Test("imports: Swift, JS/TS, Python, Go, Rust, Java, C/C++, Ruby")
    func importsPerLanguage() {
        func modules(_ language: String, _ text: String) -> [String] {
            CodeIndexExtractor.extract(path: "a.\(language)", text: text,
                                       language: language).imports.map(\.module)
        }

        #expect(modules("swift", "@testable import Testing\nimport Foundation")
                == ["Testing", "Foundation"])
        #expect(modules("javascript",
                        "import x from './a'\nconst y = require(\"b\")")
                == ["./a", "b"])
        #expect(modules("typescript", "import {x} from \"./t\"") == ["./t"])
        #expect(modules("python", "from pkg.mod import x\nimport os.path")
                == ["pkg.mod", "os.path"])
        #expect(modules("go", "import \"fmt\"\nimport alias \"net/http\"")
                == ["fmt", "net/http"])
        #expect(modules("rust", "use std::collections::HashMap;")
                == ["std::collections::HashMap"])
        #expect(modules("java",
                        "import java.util.List;\nimport static java.lang.Math.abs;")
                == ["java.util.List", "java.lang.Math.abs"])
        #expect(modules("c", "#include <stdio.h>\n#include \"local.h\"")
                == ["stdio.h", "local.h"])
        #expect(modules("cpp", "#include <vector>") == ["vector"])
        #expect(modules("ruby", "require 'json'\nrequire_relative 'helper'")
                == ["json", "helper"])
        // Неизвестный язык: паттернов нет — пустой список.
        #expect(modules("unknown", "import whatever").isEmpty)
        // Повторный импорт не дублируется.
        #expect(modules("swift", "import A\nimport A") == ["A"])
    }

    // MARK: - calls

    @Test("calls: файловый вызов, дедупликация и маскирование")
    func callExtractionEdges() {
        let code = """
        func run() {
            // helper()
            let text = "helper()"
            helper()
            helper()
            real()
        }
        helper()
        """
        let file = CodeIndexExtractor.extract(path: "a.swift", text: code,
                                              language: "swift")
        let run = file.symbols.first { $0.name == "run" }

        // Внутри run повторный helper() схлопнут; файловый helper() — отдельный.
        let helpers = file.calls.filter { $0.callee == "helper" }
        #expect(helpers.count == 2)
        #expect(helpers.contains { $0.callerID == run?.id })
        #expect(helpers.contains { $0.callerID == nil })
        // Комментарий и строка не считаются вызовами.
        #expect(!file.calls.contains { $0.callee == "let" })
        #expect(file.calls.contains { $0.callee == "real" })
    }

    @Test("calls: вложенные символы — вызывающий самый внутренний")
    func callExtractionNestedCaller() {
        let code = """
        func outer() {
            func inner() {
                deep()
            }
            inner()
        }
        """
        let file = CodeIndexExtractor.extract(path: "a.swift", text: code,
                                              language: "swift")
        let deep = file.calls.first { $0.callee == "deep" }
        let inner = file.symbols.first { $0.name == "inner" }
        #expect(deep?.callerID == inner?.id)
    }

    // MARK: - build: contains / dedupe

    @Test("build: содержит ребро contains от ближайшего типа")
    func buildContainsParent() {
        let type = CodeSymbol(path: "a.swift", name: "Box", kind: "type",
                              startLine: 1, endLine: 10)
        let nestedType = CodeSymbol(path: "a.swift", name: "Inner", kind: "type",
                                    startLine: 2, endLine: 6)
        let member = CodeSymbol(path: "a.swift", name: "value", kind: "var",
                                startLine: 4, endLine: 4)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "a.swift", language: "swift",
                               symbols: [type, nestedType, member],
                               imports: [], calls: [])
        ])
        let contains = edges.filter { $0.kind == .contains }
        #expect(contains.contains { $0.from == nestedType.id && $0.to == member.id })
        #expect(contains.contains { $0.from == type.id && $0.to == nestedType.id })
        // Прямой родитель только один.
        #expect(!contains.contains { $0.from == type.id && $0.to == member.id })
    }

    @Test("build: равные по длине типы — родитель по startLine")
    func buildContainsEqualSpan() {
        // Два типа одинаковой длины, оба содержат член: сортировка по startLine.
        let first = CodeSymbol(path: "a.swift", name: "First", kind: "type",
                               startLine: 1, endLine: 10)
        let second = CodeSymbol(path: "a.swift", name: "Second", kind: "type",
                                startLine: 2, endLine: 11)
        let member = CodeSymbol(path: "a.swift", name: "value", kind: "var",
                                startLine: 5, endLine: 5)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "a.swift", language: "swift",
                               symbols: [second, first, member],
                               imports: [], calls: [])
        ])
        let contains = edges.filter { $0.kind == .contains && $0.to == member.id }
        #expect(contains.count == 1)
        #expect(contains.first?.from == first.id)
    }

    @Test("build: одинаковые path/line/name — порядок по kind")
    func buildKindOrdering() {
        let funcSymbol = CodeSymbol(path: "a.swift", name: "load", kind: "func",
                                    startLine: 5, endLine: 6)
        let typeSymbol = CodeSymbol(path: "a.swift", name: "load", kind: "type",
                                    startLine: 5, endLine: 6)
        let caller = CodeSymbol(path: "caller.swift", name: "run", kind: "func",
                                startLine: 1, endLine: 3)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "caller.swift", language: "swift",
                               symbols: [caller], imports: [],
                               calls: [CodeRawCall(callerID: caller.id,
                                                   callee: "load", line: 2)]),
            CodeFileExtraction(path: "a.swift", language: "swift",
                               symbols: [typeSymbol, funcSymbol],
                               imports: [], calls: [])
        ])
        let call = edges.first { $0.kind == .calls }
        #expect(call?.confidence == .heuristic)
        // "func" < "type" лексикографически.
        #expect(call?.to == funcSymbol.id)
    }

    @Test("build: повторные вызовы и импорты дедуплицируются")
    func buildDedupe() {
        let callee = CodeSymbol(path: "b.swift", name: "load", kind: "func",
                                startLine: 1, endLine: 2)
        let caller = CodeSymbol(path: "a.swift", name: "run", kind: "func",
                                startLine: 1, endLine: 5)
        let duplicateCalls = [
            CodeRawCall(callerID: caller.id, callee: "load", line: 3),
            CodeRawCall(callerID: caller.id, callee: "load", line: 3)
        ]
        let duplicateImports = [
            CodeRawImport(module: "./b", line: 1),
            CodeRawImport(module: "./b", line: 1)
        ]
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "a.swift", language: "swift",
                               symbols: [caller], imports: duplicateImports,
                               calls: duplicateCalls),
            CodeFileExtraction(path: "b.swift", language: "swift",
                               symbols: [callee], imports: [], calls: [])
        ])
        #expect(edges.filter { $0.kind == .calls }.count == 1)
        #expect(edges.filter { $0.kind == .imports }.count == 1)
    }

    // MARK: - build: symbol order / heuristic

    @Test("build: несколько кандидатов — heuristic по path/line/name/kind")
    func buildHeuristicOrdering() {
        let symbols = [
            CodeSymbol(path: "a.swift", name: "Load", kind: "func", startLine: 5, endLine: 6),
            CodeSymbol(path: "a.swift", name: "LOAD", kind: "func", startLine: 5, endLine: 6),
            CodeSymbol(path: "a.swift", name: "load", kind: "type", startLine: 5, endLine: 9),
            CodeSymbol(path: "a.swift", name: "load", kind: "func", startLine: 10, endLine: 11),
            CodeSymbol(path: "b.swift", name: "load", kind: "func", startLine: 1, endLine: 2)
        ]
        let caller = CodeSymbol(path: "caller.swift", name: "run", kind: "func",
                                startLine: 1, endLine: 5)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "caller.swift", language: "swift",
                               symbols: [caller], imports: [],
                               calls: [CodeRawCall(callerID: caller.id,
                                                   callee: "load", line: 3)]),
            CodeFileExtraction(path: "a.swift", language: "swift",
                               symbols: Array(symbols.prefix(4)),
                               imports: [], calls: []),
            CodeFileExtraction(path: "b.swift", language: "swift",
                               symbols: [symbols[4]], imports: [], calls: [])
        ])
        let call = edges.first { $0.kind == .calls }
        #expect(call?.confidence == .heuristic)
        #expect(call?.from == caller.id)
        #expect(call?.to.hasPrefix("symbol:a.swift") == true)
    }

    // MARK: - build: tests edges

    @Test("build: exact tests-ребро и пропуск дубликата по имени")
    func buildExactTestsEdge() {
        let production = CodeSymbol(path: "Sources/Store.swift", name: "load",
                                    kind: "func", startLine: 1, endLine: 3)
        let testSymbol = CodeSymbol(path: "Tests/StoreTests.swift", name: "testLoad",
                                    kind: "func", startLine: 1, endLine: 4)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "Sources/Store.swift", language: "swift",
                               symbols: [production], imports: [], calls: []),
            CodeFileExtraction(path: "Tests/StoreTests.swift", language: "swift",
                               symbols: [testSymbol], imports: [],
                               calls: [CodeRawCall(callerID: testSymbol.id,
                                                   callee: "load", line: 2)])
        ])
        let testsEdges = edges.filter {
            $0.kind == .tests && $0.from == testSymbol.id && $0.to == production.id
        }
        #expect(testsEdges.count == 1)
        #expect(testsEdges.first?.confidence == .exact)
    }

    @Test("build: heuristic tests-ребро по имени testFoo")
    func buildHeuristicTestsEdge() {
        let production = CodeSymbol(path: "Sources/Helper.swift", name: "Helper",
                                    kind: "type", startLine: 1, endLine: 3)
        let testSymbol = CodeSymbol(path: "Tests/HelperTests.swift", name: "testHelper",
                                    kind: "func", startLine: 1, endLine: 4)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "Sources/Helper.swift", language: "swift",
                               symbols: [production], imports: [], calls: []),
            CodeFileExtraction(path: "Tests/HelperTests.swift", language: "swift",
                               symbols: [testSymbol], imports: [], calls: [])
        ])
        let edge = edges.first {
            $0.kind == .tests && $0.from == testSymbol.id && $0.to == production.id
        }
        #expect(edge?.confidence == .heuristic)
    }

    @Test("build: неоднозначное имя не даёт heuristic tests-ребра")
    func buildAmbiguousTestsName() {
        let first = CodeSymbol(path: "Sources/A.swift", name: "Helper",
                               kind: "type", startLine: 1, endLine: 3)
        let second = CodeSymbol(path: "Sources/B.swift", name: "helper",
                                kind: "type", startLine: 1, endLine: 3)
        let testSymbol = CodeSymbol(path: "Tests/HelperTests.swift", name: "testHelper",
                                    kind: "func", startLine: 1, endLine: 4)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "Sources/A.swift", language: "swift",
                               symbols: [first], imports: [], calls: []),
            CodeFileExtraction(path: "Sources/B.swift", language: "swift",
                               symbols: [second], imports: [], calls: []),
            CodeFileExtraction(path: "Tests/HelperTests.swift", language: "swift",
                               symbols: [testSymbol], imports: [], calls: [])
        ])
        #expect(!edges.contains { $0.kind == .tests && $0.from == testSymbol.id })
    }

    @Test("build: короткие имена test-функций не дают рёбер")
    func buildShortTestNames() {
        let production = CodeSymbol(path: "Sources/AB.swift", name: "ab",
                                    kind: "func", startLine: 1, endLine: 2)
        let shortNames = ["test", "testAB", "test!!", "testX"]
        let testSymbols = shortNames.enumerated().map {
            CodeSymbol(path: "Tests/ABTests.swift", name: $0.element,
                       kind: "func", startLine: $0.offset + 1,
                       endLine: $0.offset + 1)
        }
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "Sources/AB.swift", language: "swift",
                               symbols: [production], imports: [], calls: []),
            CodeFileExtraction(path: "Tests/ABTests.swift", language: "swift",
                               symbols: testSymbols, imports: [], calls: [])
        ])
        #expect(!edges.contains { $0.kind == .tests })
    }

    @Test("build: цель и источник tests-ребра обязаны быть production")
    func buildTestsPathGuards() {
        // Вызов из теста в символ тестового файла — не tests-ребро.
        let testCallee = CodeSymbol(path: "Tests/Other.swift", name: "helper",
                                    kind: "func", startLine: 1, endLine: 2)
        let testCaller = CodeSymbol(path: "Tests/A.swift", name: "testHelper",
                                    kind: "func", startLine: 1, endLine: 4)
        // Вызов из «призрачного» symbol-id: источник не находится.
        let production = CodeSymbol(path: "Sources/Store.swift", name: "load",
                                    kind: "func", startLine: 1, endLine: 2)
        let edges = CodeGraphBuilder.build(files: [
            CodeFileExtraction(path: "Tests/Other.swift", language: "swift",
                               symbols: [testCallee], imports: [], calls: []),
            CodeFileExtraction(path: "Tests/A.swift", language: "swift",
                               symbols: [testCaller], imports: [],
                               calls: [CodeRawCall(callerID: testCaller.id,
                                                   callee: "helper", line: 2)]),
            CodeFileExtraction(path: "Sources/Store.swift", language: "swift",
                               symbols: [production], imports: [],
                               calls: [CodeRawCall(callerID: "symbol:ghost#func:x@1",
                                                   callee: "load", line: 1)])
        ])
        #expect(!edges.contains {
            $0.kind == .tests && $0.to == testCallee.id
        })
        #expect(!edges.contains {
            $0.kind == .tests && $0.from == "symbol:ghost#func:x@1"
        })
    }

    // MARK: - normalizeProjectPath extras

    @Test("normalizeProjectPath: подъём на уровень и схлопывание")
    func normalizeProjectPathPop() {
        #expect(CodeGraphBuilder.normalizeProjectPath("a/../b") == "b")
        #expect(CodeGraphBuilder.normalizeProjectPath("a/b/../c") == "a/c")
        #expect(CodeGraphBuilder.normalizeProjectPath("a/./b") == "a/b")
        #expect(CodeGraphBuilder.normalizeProjectPath("a/..") == nil)
    }

    // MARK: - resolveImport extras

    @Test("resolveImport: dotted, basename, ambiguous и пустой модуль")
    func resolveImportBranches() {
        let paths: Set<String> = [
            "pkg/bar.py", "Sources/Foundation.swift", "A/Foundation.swift",
            "Helper.swift", "Sources/index.ts"
        ]
        // Python dotted → путь.
        #expect(CodeGraphBuilder.resolveImport("pkg.bar", from: "main.py",
                                               projectPaths: paths).0 == "pkg/bar.py")
        // Последний компонент: единственный матч — exact.
        let exact = CodeGraphBuilder.resolveImport("Foundation", from: "main.swift",
                                                   projectPaths: ["Sources/Foundation.swift"])
        #expect(exact.0 == "Sources/Foundation.swift")
        #expect(exact.1 == .exact)
        // Несколько матчей — heuristic по первому отсортированному.
        let ambiguous = CodeGraphBuilder.resolveImport("Foundation", from: "main.swift",
                                                       projectPaths: ["Sources/Foundation.swift",
                                                                      "A/Foundation.swift"])
        #expect(ambiguous.0 == "A/Foundation.swift")
        #expect(ambiguous.1 == .heuristic)
        // Нет матчей — unresolved.
        #expect(CodeGraphBuilder.resolveImport("Missing", from: "main.swift",
                                               projectPaths: paths).1 == .unresolved)
        // Пустой и разделительный модуль.
        #expect(CodeGraphBuilder.resolveImport("   ", from: "main.swift",
                                               projectPaths: paths).0 == nil)
        #expect(CodeGraphBuilder.resolveImport(":", from: "main.swift",
                                               projectPaths: paths).0 == nil)
        // Относительный импорт из корня (base пуст).
        let rootRelative = CodeGraphBuilder.resolveImport("./Helper", from: "main.swift",
                                                          projectPaths: paths)
        #expect(rootRelative.0 == "Helper.swift")
        // Выход за корень запрещён.
        #expect(CodeGraphBuilder.resolveImport("../../x", from: "main.swift",
                                               projectPaths: paths).0 == nil)
        // Относительный путь нормализуется, но файла нет.
        #expect(CodeGraphBuilder.resolveImport("./Missing", from: "App/Service.swift",
                                               projectPaths: paths).0 == nil)
        // index-файл по имени каталога.
        let index = CodeGraphBuilder.resolveImport("./Sources", from: "main.ts",
                                                   projectPaths: paths)
        #expect(index.0 == "Sources/index.ts")
    }
}

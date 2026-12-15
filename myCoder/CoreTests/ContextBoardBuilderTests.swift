import Testing
import Foundation
@testable import MyCoderCore

@MainActor
@Suite("Context board — структурная карта проекта для локальной модели")
struct ContextBoardBuilderTests {

    private func record(path: String,
                        language: String = "swift",
                        size: Int = 1024,
                        text: String? = nil) -> FileIndexRecord {
        FileIndexRecord(path: path,
                        hash: "h-\(path)",
                        size: size,
                        lastModified: 1_700_000_000,
                        language: language,
                        searchableText: text)
    }

    private let swiftSource = """
    import Foundation

    /// Хранилище провайдеров.
    final class ProviderStore {
        private var cache: [String: Int] = [:]

        func load(id: String) -> Int {
            cache[id] ?? 0
        }
    }
    """

    @Test("Доска содержит по записи на каждый индексируемый файл")
    func boardHasOneEntryPerFile() {
        let board = ContextBoardBuilder.build(
            projectPath: "/tmp/demo",
            records: [
                record(path: "Sources/App.swift", text: swiftSource),
                record(path: "Sources/Store.swift", text: "import Foundation\nstruct Store {}\n")
            ]
        )
        #expect(board.entries.count == 2)
        #expect(board.entries.map(\.path) == ["Sources/App.swift", "Sources/Store.swift"])
        #expect(board.projectPath == "/tmp/demo")
    }

    @Test("Символы, импорты и документация извлекаются из файла")
    func entryCarriesSymbolsImportsAndDoc() {
        let board = ContextBoardBuilder.build(
            projectPath: "/tmp/demo",
            records: [record(path: "Sources/App.swift", text: swiftSource)]
        )
        let entry = board.entries.first
        #expect(entry != nil)
        let names = entry?.symbols.map(\.name) ?? []
        #expect(names.contains("ProviderStore"))
        #expect(names.contains("load"))
        #expect(entry?.imports.contains("Foundation") == true)
        #expect(entry?.doc?.contains("Хранилище провайдеров") == true)
    }

    @Test("Секреты и бинарные файлы не попадают в доску")
    func secretsAndBinariesAreExcluded() {
        let board = ContextBoardBuilder.build(
            projectPath: "/tmp/demo",
            records: [
                record(path: "Sources/App.swift", text: swiftSource),
                record(path: ".env", text: "SECRET=1"),
                record(path: "certs/server.pem", text: "-----BEGIN-----"),
                record(path: "bin/tool", language: "binary", text: nil)
            ]
        )
        #expect(board.entries.map(\.path) == ["Sources/App.swift"])
    }

    @Test("Рендер доски показывает путь, символы и импорты")
    func renderShowsStructure() {
        let board = ContextBoardBuilder.build(
            projectPath: "/tmp/demo",
            records: [record(path: "Sources/App.swift", text: swiftSource)]
        )
        let text = ContextBoardBuilder.render(board)
        #expect(text.contains("Sources/App.swift"))
        #expect(text.contains("ProviderStore"))
        #expect(text.contains("Foundation"))
        #expect(text.contains("swift"))
    }

    @Test("Пустой проект даёт пустую доску без ошибок")
    func emptyBoard() {
        let board = ContextBoardBuilder.build(projectPath: "/tmp/demo", records: [])
        #expect(board.entries.isEmpty)
        #expect(ContextBoardBuilder.render(board).isEmpty)
    }

    @Test("Количество символов на файл ограничивается")
    func symbolsAreCapped() {
        let many = (0..<50).map { "func symbol\($0)() {}" }.joined(separator: "\n")
        let board = ContextBoardBuilder.build(
            projectPath: "/tmp/demo",
            records: [record(path: "Sources/Many.swift", text: many)],
            maxSymbolsPerFile: 5
        )
        #expect(board.entries.first?.symbols.count == 5)
    }

    // MARK: - imports по языкам (чистая static-функция)

    @Test("imports: swift — import и @testable import, пустой модуль игнорируется")
    func importsSwift() {
        #expect(ContextBoardBuilder.imports(in: "import Foundation\n@testable import myCoder", language: "swift")
                == ["Foundation", "myCoder"])
        #expect(ContextBoardBuilder.imports(in: "import ", language: "swift").isEmpty)
        #expect(ContextBoardBuilder.imports(in: "let x = 1", language: "swift").isEmpty)
    }

    @Test("imports: python — import и from")
    func importsPython() {
        #expect(ContextBoardBuilder.imports(in: "import os\nfrom foo import bar", language: "python")
                == ["os", "foo"])
    }

    @Test("imports: javascript/typescript — import … from")
    func importsJS() {
        #expect(ContextBoardBuilder.imports(in: "import x from 'mod'", language: "javascript") == ["mod"])
        #expect(ContextBoardBuilder.imports(in: "import x", language: "typescript").isEmpty)
    }

    @Test("imports: go/rust/java — синтаксис каждого языка")
    func importsGoRustJava() {
        #expect(ContextBoardBuilder.imports(in: "import \"fmt\"", language: "go") == ["fmt"])
        #expect(ContextBoardBuilder.imports(in: "use std::io", language: "rust") == ["std::io"])
        #expect(ContextBoardBuilder.imports(in: "import java.util;", language: "java") == ["java.util"])
    }

    @Test("imports: неподдерживаемый язык — пусто; дубликаты убираются")
    func importsUnsupportedAndDedup() {
        #expect(ContextBoardBuilder.imports(in: "import Foundation", language: "markdown").isEmpty)
        #expect(ContextBoardBuilder.imports(in: "import A\nimport A", language: "swift") == ["A"])
    }

    // MARK: - documentation по языкам

    @Test("documentation: swift — /// после пустых/comment/import строк")
    func documentationSwift() {
        #expect(ContextBoardBuilder.documentation(in: "///\n// comment\nimport X\n/// Doc\nstruct S {}", language: "swift")
                == "Doc")
        #expect(ContextBoardBuilder.documentation(in: "struct S {}", language: "swift") == nil)
    }

    @Test("documentation: python — docstring")
    func documentationPython() {
        #expect(ContextBoardBuilder.documentation(in: "\"\"\"First line\nsecond\"\"\"\nx = 1", language: "python")
                == "First line")
        #expect(ContextBoardBuilder.documentation(in: "x = 1", language: "python") == nil)
    }

    @Test("documentation: C-подобные языки — /** … */")
    func documentationCStyle() {
        #expect(ContextBoardBuilder.documentation(in: "/** Doc */\nint main() {}", language: "java") == "Doc")
        #expect(ContextBoardBuilder.documentation(in: "int main() {}", language: "cpp") == nil)
    }

    @Test("documentation: неподдерживаемый язык — nil")
    func documentationUnsupported() {
        #expect(ContextBoardBuilder.documentation(in: "/// Doc", language: "markdown") == nil)
    }

    // MARK: - tokens (чистая static-функция)

    @Test("tokens: минимальная длина (≥3), регистр, лимит")
    func tokensEdges() {
        let set = ContextBoardBuilder.tokens(in: "ab abc ABC ABC abc-def ___ a1", limit: 400)
        #expect(!set.contains("ab"))
        #expect(!set.contains("a1"))
        #expect(set.contains("abc"))
        #expect(set.contains("def"))
        #expect(ContextBoardBuilder.tokens(in: "aaaa bbbb", limit: 1).count == 1)
    }
}

import Testing
import Foundation
@testable import MyCoderCore

@MainActor
@Suite("Symbol name extractor — объявления функций/типов/переменных")
struct SymbolNameExtractorTests {

    @Test("Swift: функции, типы и переменные с номерами строк")
    func swiftDeclarations() {
        let source = """
        import Foundation

        /// Документация хранителя.
        final class ProviderStore {
            private var cache: [String: Int] = [:]

            func load(id: String) -> Int {
                cache[id] ?? 0
            }

            struct Entry {
                let key: String
            }
        }
        """
        let declarations = SymbolNameExtractor.declarations(in: source, language: "swift")
        let names = declarations.map(\.name)
        #expect(names.contains("ProviderStore"))
        #expect(names.contains("load"))
        #expect(names.contains("Entry"))
        #expect(names.contains("cache"))
        #expect(declarations.first(where: { $0.name == "ProviderStore" })?.kind == "type")
        #expect(declarations.first(where: { $0.name == "load" })?.kind == "func")
        #expect(declarations.first(where: { $0.name == "cache" })?.kind == "var")
        #expect(declarations.first(where: { $0.name == "ProviderStore" })?.line == 4)
    }

    @Test("Swift: объявления внутри строк и комментариев не попадают в список")
    func swiftIgnoresStringsAndComments() {
        let source = """
        // func commentedOut() {}
        let sample = "func alsoCommented() {}"
        /* func blockCommented() {} */
        func real() {}
        """
        let names = SymbolNameExtractor.declarations(in: source, language: "swift").map(\.name)
        #expect(names.contains("real"))
        #expect(!names.contains("commentedOut"))
        #expect(!names.contains("alsoCommented"))
        #expect(!names.contains("blockCommented"))
    }

    @Test("Python: функции и классы")
    func pythonDeclarations() {
        let source = """
        import os

        class SearchService:
            def query(self, term):
                # def helper():
                return term

        def build_index(path):
            return None
        """
        let declarations = SymbolNameExtractor.declarations(in: source, language: "python")
        #expect(declarations.contains(SymbolDeclaration(name: "SearchService", kind: "type", line: 3)))
        #expect(declarations.contains(SymbolDeclaration(name: "query", kind: "func", line: 4)))
        #expect(declarations.contains(SymbolDeclaration(name: "build_index", kind: "func", line: 8)))
        #expect(!declarations.contains { $0.name == "helper" })
    }

    @Test("JavaScript/TypeScript: function, const, class")
    func javascriptDeclarations() {
        let source = """
        export class Engine {
            start() {}
        }
        export function boot(engine) {
            return engine.start();
        }
        const helper = (x) => x * 2;
        let counter = 0;
        """
        let declarations = SymbolNameExtractor.declarations(in: source, language: "javascript")
        #expect(declarations.contains(SymbolDeclaration(name: "Engine", kind: "type", line: 1)))
        #expect(declarations.contains(SymbolDeclaration(name: "boot", kind: "func", line: 4)))
        #expect(declarations.contains(SymbolDeclaration(name: "helper", kind: "var", line: 7)))
        #expect(declarations.contains(SymbolDeclaration(name: "counter", kind: "var", line: 8)))
    }

    @Test("Go: функции, методы и структуры")
    func goDeclarations() {
        let source = """
        package main

        type Server struct {
            port int
        }

        func (s *Server) Start() error {
            return nil
        }

        func main() {
            _ = Server{}
        }
        """
        let declarations = SymbolNameExtractor.declarations(in: source, language: "go")
        #expect(declarations.contains(SymbolDeclaration(name: "Server", kind: "type", line: 3)))
        #expect(declarations.contains(SymbolDeclaration(name: "Start", kind: "func", line: 7)))
        #expect(declarations.contains(SymbolDeclaration(name: "main", kind: "func", line: 11)))
    }

    @Test("Rust: fn, struct, enum, trait")
    func rustDeclarations() {
        let source = """
        pub struct Engine {
            id: u32,
        }

        pub enum Mode {
            Fast,
        }

        trait Runner {
            fn run(&self);
        }

        fn main() {}
        """
        let declarations = SymbolNameExtractor.declarations(in: source, language: "rust")
        #expect(declarations.contains(SymbolDeclaration(name: "Engine", kind: "type", line: 1)))
        #expect(declarations.contains(SymbolDeclaration(name: "Mode", kind: "type", line: 5)))
        #expect(declarations.contains(SymbolDeclaration(name: "Runner", kind: "type", line: 9)))
        #expect(declarations.contains(SymbolDeclaration(name: "run", kind: "func", line: 10)))
        #expect(declarations.contains(SymbolDeclaration(name: "main", kind: "func", line: 13)))
    }

    @Test("C/Java: функции и классы")
    func cLikeDeclarations() {
        let source = """
        class Cache {
        };

        int compute(int value) {
            return value;
        }
        """
        let declarations = SymbolNameExtractor.declarations(in: source, language: "java")
        #expect(declarations.contains(SymbolDeclaration(name: "Cache", kind: "type", line: 1)))
        #expect(declarations.contains(SymbolDeclaration(name: "compute", kind: "func", line: 4)))
    }

    @Test("маскирование: пустой текст, неизвестный язык, незакрытая строка")
    func maskingEdges() {
        #expect(SymbolNameExtractor.maskedText("", language: "swift").isEmpty)
        #expect(SymbolNameExtractor.maskedText("func keep() {}", language: "brainfuck")
            == "func keep() {}")

        let unterminated = """
        def f():
            s = \"\"\"unfinished text
            def ghost():
        """
        let masked = SymbolNameExtractor.maskedText(unterminated, language: "python")
        #expect(!masked.contains("unfinished"))
        #expect(!masked.contains("ghost"))

        let escaped = #"let s = "he said \"hi\""; func real() {}"#
        let escapedMasked = SymbolNameExtractor.maskedText(escaped, language: "swift")
        #expect(escapedMasked.contains("func real()"))
    }

    @Test("заблокированные имена не попадают в граф")
    func blockedNamesAreIgnored() {
        let declarations = SymbolNameExtractor.declarations(in: "func if() {}\nfunc real() {}", language: "swift")
        #expect(!declarations.contains { $0.name == "if" })
        #expect(declarations.contains { $0.name == "real" })
    }

    @Test("Python-блок с табуляцией и пустыми строками")
    func pythonTabsAndBlankLines() {
        let source = """
        def outer():
        \tvalue = 1
        \tif value:
        \t\tpass

        \tdone = 2

        def after():
        \tpass
        """
        let blocks = SymbolNameExtractor.blocks(in: source, language: "python")
        let outer = blocks.first(where: { $0.name == "outer" })
        #expect(outer?.startLine == 1)
        #expect(outer?.endLine == 6)
        #expect(blocks.first(where: { $0.name == "after" })?.startLine == 8)
    }

    @Test("Неизвестный язык не выдаёт объявлений и не падает")
    func unknownLanguage() {
        let source = "func whatever() {}"
        #expect(SymbolNameExtractor.declarations(in: source, language: "markdown").isEmpty)
    }

    @Test("HTML: JS-символы берутся только из <script>, с верными строками")
    func htmlScriptSymbols() {
        // Живой кейс: standalone aquarium.html с инлайн-JS целиком не попадал
        // в граф кода — для html правил не было вовсе.
        let source = """
        <!DOCTYPE html>
        <html><body>
        <p>function proseOnly() { return "не символ"; }</p>
        <script>
        const scenePath = "aquarium";
        function createScene() {
          const local = "function fakeInString() {}";
          return scenePath + local;
        }
        class AquariumRenderer { }
        </script>
        <script type="module">
        function animate() { createScene(); }
        </script>
        </body></html>
        """
        let declarations = SymbolNameExtractor.declarations(in: source, language: "html")
        let names = declarations.map(\.name)
        #expect(names.contains("createScene"))
        #expect(names.contains("scenePath"))
        #expect(names.contains("AquariumRenderer"))
        #expect(names.contains("animate"))
        #expect(!names.contains("proseOnly"), "проза вне <script> — не символ")
        #expect(!names.contains("fakeInString"), "строка внутри скрипта — не символ")
        #expect(declarations.first(where: { $0.name == "createScene" })?.line == 6)
        let blocks = SymbolNameExtractor.blocks(in: source, language: "html")
        #expect(blocks.first(where: { $0.name == "createScene" })?.endLine == 9)
    }
}

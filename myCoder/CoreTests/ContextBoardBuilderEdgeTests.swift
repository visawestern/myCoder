import Foundation
import Testing
@testable import MyCoderCore

/// Непокрытые ветви `ContextBoardBuilder`: imports для всех языков (swift
/// @testable, python from-import, js/go/rust/java) и documentation (swift ///,
/// python docstring, JS /** */). Чистая логика, без диска.
@Suite("Контекстная доска — парсинг импортов и документации")
struct ContextBoardBuilderEdgeTests {

    // MARK: - imports

    @Test("imports: swift — import и @testable import, дедуп")
    func swiftImports() {
        let text = """
        import Foundation
        @testable import myCoder
        import Foundation
        // import NotCode
        """
        #expect(ContextBoardBuilder.imports(in: text, language: "swift") == ["Foundation", "myCoder"])
    }

    @Test("imports: python — import и from foo import bar")
    func pythonImports() {
        let text = """
        import os
        from foo import bar
        from baz.qux import thing
        """
        #expect(ContextBoardBuilder.imports(in: text, language: "python") == ["os", "foo", "baz.qux"])
    }

    @Test("imports: javascript/typescript — import … from")
    func jsImports() {
        let text = #"import React from 'react'"# + "\n" + #"import {x} from "mod""#
        #expect(ContextBoardBuilder.imports(in: text, language: "javascript") == ["react", "mod"])
        #expect(ContextBoardBuilder.imports(in: text, language: "typescript") == ["react", "mod"])
    }

    @Test("imports: go/rust/java")
    func goRustJavaImports() {
        #expect(ContextBoardBuilder.imports(in: "import \"fmt\"", language: "go") == ["fmt"])
        #expect(ContextBoardBuilder.imports(in: "use std::io;", language: "rust") == ["std::io;"])
        #expect(ContextBoardBuilder.imports(in: "import java.util.List;", language: "java") == ["java.util.List"])
    }

    @Test("imports: неподдерживаемый язык → пусто")
    func unsupportedImports() {
        #expect(ContextBoardBuilder.imports(in: "import anything", language: "markdown").isEmpty)
        #expect(ContextBoardBuilder.imports(in: "import anything", language: "json").isEmpty)
    }

    // MARK: - documentation

    @Test("documentation: swift — первая /// строка, пропуск // и import")
    func swiftDocumentation() {
        let text = """
        // regular comment
        import Foundation
        /// Doc line one
        /// Doc line two
        struct Foo {}
        """
        #expect(ContextBoardBuilder.documentation(in: text, language: "swift") == "Doc line one")
    }

    @Test("documentation: swift — пустая /// и отсутствие доков")
    func swiftDocumentationEmpty() {
        #expect(ContextBoardBuilder.documentation(in: "///   \nstruct Foo {}", language: "swift") == nil)
        #expect(ContextBoardBuilder.documentation(in: "struct Foo {}", language: "swift") == nil)
        #expect(ContextBoardBuilder.documentation(in: "", language: "swift") == nil)
    }

    @Test("documentation: python — docstring и его отсутствие")
    func pythonDocumentation() {
        let text = "\"\"\"First doc line\nsecond line\"\"\"\ncode"
        #expect(ContextBoardBuilder.documentation(in: text, language: "python") == "First doc line")
        #expect(ContextBoardBuilder.documentation(in: "code", language: "python") == nil)
        #expect(ContextBoardBuilder.documentation(in: "\"\"\"   \"\"\"", language: "python") == nil)
    }

    @Test("documentation: JS/Java — /** … */ и пусто")
    func javadocDocumentation() {
        let text = "/**\n * Doc text\n */\nfunction f() {}"
        #expect(ContextBoardBuilder.documentation(in: text, language: "javascript") == "Doc text")
        #expect(ContextBoardBuilder.documentation(in: text, language: "java") == "Doc text")
        let single = "/** One line */"
        #expect(ContextBoardBuilder.documentation(in: single, language: "typescript") == "One line")
        #expect(ContextBoardBuilder.documentation(in: "code", language: "javascript") == nil)
    }

    @Test("documentation: неподдерживаемый язык → nil")
    func unsupportedDocumentation() {
        #expect(ContextBoardBuilder.documentation(in: "/// doc", language: "markdown") == nil)
    }
}

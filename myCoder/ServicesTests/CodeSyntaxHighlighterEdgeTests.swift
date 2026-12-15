import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Крайние случаи токенизатора: неизвестный язык, TypeScript-ключевые слова,
/// незакрытые комментарии/строки, экспоненты в числах и границы маркеров.
///
/// Входы: строки кода и имя языка.
/// Выходы: токены с ожидаемыми видами; исходный текст сохраняется.
/// Зависимости: только Foundation; production-код не меняется.
@Suite("Подсветка синтаксиса — крайние случаи")
struct CodeSyntaxHighlighterEdgeTests {

    private func kinds(_ code: String, _ language: String) -> [CodeToken] {
        CodeSyntaxHighlighter.tokenize(code, language: language)
    }

    private func kind(of text: String, in tokens: [CodeToken]) -> CodeTokenKind? {
        tokens.first { $0.text == text }?.kind
    }

    @Test("Неизвестный язык красится по общим C-правилам")
    func unknownLanguageUsesCLike() {
        let code = "// note\nint x = 42; \"s\""
        let tokens = kinds(code, "brainfuck")

        #expect(kind(of: "// note", in: tokens) == .comment)
        #expect(kind(of: "42", in: tokens) == .number)
        #expect(tokens.contains { $0.kind == .string })
        #expect(tokens.map(\.text).joined() == code)
    }

    @Test("TypeScript: interface/type/readonly — ключевые, объявление — тип")
    func typescriptKeywords() {
        let code = "interface Foo { readonly x: number }"
        let tokens = kinds(code, "typescript")

        #expect(kind(of: "interface", in: tokens) == .keyword)
        #expect(kind(of: "Foo", in: tokens) == .type)
        #expect(kind(of: "readonly", in: tokens) == .keyword)
        #expect(kind(of: "number", in: tokens) == .keyword)
        #expect(tokens.map(\.text).joined() == code)

        // В JavaScript эти слова — не ключевые.
        let jsTokens = kinds(code, "javascript")
        #expect(kind(of: "interface", in: jsTokens) == nil)
        #expect(kind(of: "readonly", in: jsTokens) == nil)
    }

    @Test("Незакрытый блочный комментарий съедает остаток файла")
    func unterminatedBlockComment() {
        let code = "/* open\nstill"
        let tokens = kinds(code, "swift")

        #expect(tokens.count == 1)
        #expect(tokens[0].kind == .comment)
        #expect(tokens[0].text == code)
    }

    @Test("Незакрытый HTML-комментарий и закрытый комментарий")
    func htmlComments() {
        let open = "<!-- open"
        let openTokens = kinds(open, "html")
        #expect(openTokens.count == 1)
        #expect(openTokens[0].kind == .comment)
        #expect(openTokens[0].text == open)

        let closed = "<!-- x --><b>"
        let closedTokens = kinds(closed, "html")
        #expect(kind(of: "<!-- x -->", in: closedTokens) == .comment)
        #expect(closedTokens.map(\.text).joined() == closed)
    }

    @Test("Числа: экспонента со знаком, hex, подчёркивания и разделитель")
    func numberForms() {
        let code = "1e+5 2E-3 0xFF 1.5_0 1+2"
        let numbers = kinds(code, "swift")
            .filter { $0.kind == .number }
            .map(\.text)

        #expect(numbers == ["1e+5", "2E-3", "0xFF", "1.5_0", "1", "2"])
    }

    @Test("Незакрытая строка доходит до конца, маркер у границы не падает")
    func unterminatedStringAndBoundary() {
        let open = "\"open"
        let openTokens = kinds(open, "swift")
        #expect(openTokens.count == 1)
        #expect(openTokens[0].kind == .string)
        #expect(openTokens[0].text == open)

        // Одиночный «/» в конце: проверка «//» не выходит за границу.
        let boundary = "a/"
        let boundaryTokens = kinds(boundary, "swift")
        #expect(boundaryTokens.map(\.text).joined() == boundary)
    }

    @Test("isDiff: язык patch/diff и маркеры строк")
    func diffDetection() {
        #expect(CodeSyntaxHighlighter.isDiff(code: "", language: "diff"))
        #expect(CodeSyntaxHighlighter.isDiff(code: "", language: "PATCH"))
        #expect(CodeSyntaxHighlighter.isDiff(code: "+++ b/file", language: "swift"))
        #expect(CodeSyntaxHighlighter.isDiff(code: "--- a/file", language: "swift"))
        #expect(CodeSyntaxHighlighter.isDiff(code: "@@ -1 +1 @@", language: "swift"))
        #expect(CodeSyntaxHighlighter.isDiff(code: "diff --git a b", language: "swift"))
        #expect(CodeSyntaxHighlighter.isDiff(code: "index 123..456", language: "swift"))
        #expect(!CodeSyntaxHighlighter.isDiff(code: "let x = 1", language: "swift"))
    }

    @Test("Пустой код и diff-блок не теряют токены")
    func emptyAndDiffTokens() {
        #expect(kinds("", "swift").isEmpty)

        let diff = "--- a\n+++ b\n@@ -1 +1 @@\n-old\n+new"
        let tokens = kinds(diff, "diff")
        #expect(!tokens.isEmpty)
        #expect(tokens.map(\.text).joined() == diff)
        #expect(tokens.contains { $0.kind == .diffAdded })
        #expect(tokens.contains { $0.kind == .diffRemoved })
        #expect(tokens.contains { $0.kind == .diffMeta })
    }
}

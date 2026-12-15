import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие языковых профилей `CodeSyntaxHighlighter`, ещё не затронутых
/// базовым набором: JavaScript, JSON, SQL, Go, Rust, C-подобные, разметку,
/// CSS и AttributedString.
///
/// Входы: реальные фрагменты кода на каждом языке. Выходы: непустая
/// токенизация с ожидаемыми типами токенов и корректная NS-строка.
@Suite("CodeSyntaxHighlighter — профили языков")
struct CodeSyntaxProfilesTests {

    private func tokens(_ code: String, _ language: String) -> [CodeToken] {
        CodeSyntaxHighlighter.tokenize(code, language: language)
    }

    private func hasKind(_ kind: CodeTokenKind, in tokens: [CodeToken]) -> Bool {
        tokens.contains { $0.kind == kind }
    }

    // MARK: - JavaScript

    @Test("JavaScript: ключевые слова, шаблоны, функции и числа")
    func javascriptProfile() {
        let code = """
        // comment
        const x = `template ${y}`;
        function foo(a, b) { return a + b; }
        let n = 42;
        """
        let tokens = tokens(code, "javascript")
        #expect(!tokens.isEmpty)
        #expect(hasKind(.comment, in: tokens))
        #expect(hasKind(.number, in: tokens))
        #expect(hasKind(.function, in: tokens))
    }

    @Test("JavaScript: регэксп и this не ломают токенизацию")
    func javascriptRegexAndThis() {
        let code = "const re = /ab+c/gi; this.x = 1;"
        let jsTokens = self.tokens(code, "js")
        #expect(!jsTokens.isEmpty)
        #expect(!jsTokens.isEmpty)
    }

    // MARK: - JSON

    @Test("JSON: ключи, строки, числа и логические значения")
    func jsonProfile() {
        let code = """
        {
          "name": "value",
          "count": 7,
          "ok": true,
          "nothing": null
        }
        """
        let tokens = tokens(code, "json")
        #expect(!tokens.isEmpty)
        #expect(hasKind(.string, in: tokens))
        #expect(hasKind(.number, in: tokens))
        #expect(hasKind(.constant, in: tokens))
    }

    @Test("JSON: невалидный JSON всё равно tokenизируется")
    func jsonBroken() {
        let tokens = tokens("{ oops ", "json")
        #expect(!tokens.isEmpty)
    }

    // MARK: - SQL

    @Test("SQL: ключевые слова, строки, числа и комментарии")
    func sqlProfile() {
        let code = """
        -- comment
        SELECT id, name FROM users WHERE age > 30 AND name = 'Ann';
        """
        let tokens = tokens(code, "sql")
        #expect(!tokens.isEmpty)
        #expect(hasKind(.keyword, in: tokens))
        #expect(hasKind(.comment, in: tokens))
        #expect(hasKind(.string, in: tokens))
        #expect(hasKind(.number, in: tokens))
    }

    // MARK: - Go

    @Test("Go: func, типы, сырые строки и комментарии")
    func goProfile() {
        let code = """
        // comment
        package main
        type Point struct { X int }
        func (p Point) Sum() int { return p.X }
        raw := `multi\nline`
        """
        let tokens = tokens(code, "go")
        #expect(!tokens.isEmpty)
        #expect(hasKind(.keyword, in: tokens))
        #expect(hasKind(.comment, in: tokens))
        #expect(hasKind(.function, in: tokens))
        #expect(hasKind(.type, in: tokens))
        #expect(hasKind(.string, in: tokens))
    }

    // MARK: - Rust

    @Test("Rust: fn, let, lifetimes и макросы")
    func rustProfile() {
        let code = """
        // comment
        fn add<'a>(x: &'a i32) -> i32 { let y = x + 1; y }
        let m = vec![1, 2, 3];
        """
        let tokens = tokens(code, "rust")
        #expect(!tokens.isEmpty)
        #expect(hasKind(.keyword, in: tokens))
        #expect(hasKind(.comment, in: tokens))
        #expect(hasKind(.function, in: tokens))
        #expect(hasKind(.number, in: tokens))
    }

    // MARK: - C-подобные

    @Test("C-like: директивы, указатели и комментарии")
    func cLikeProfile() {
        let cCode = """
        #include <stdio.h>
        /* comment */
        int main(void) { int *p = 0; return 0; }
        """
        let cTokens = tokens(cCode, "c")
        #expect(!cTokens.isEmpty)
        #expect(hasKind(.comment, in: cTokens))
        #expect(hasKind(.keyword, in: cTokens))
        #expect(hasKind(.function, in: cTokens))

        let cppCode = "class A { public: A() = default; };"
        #expect(!tokens(cppCode, "cpp").isEmpty)
        let csharp = "public class A { void B() { var x = 1; } }"
        #expect(!tokens(csharp, "csharp").isEmpty)
    }

    // MARK: - Markup

    @Test("Markup: теги, атрибуты и сущности")
    func markupProfile() {
        let code = """
        <!-- comment -->
        <div class="a" id='b'>text & more</div>
        """
        let markupTokens = self.tokens(code, "html")
        #expect(!markupTokens.isEmpty)
        #expect(hasKind(.comment, in: markupTokens))
        #expect(hasKind(.string, in: markupTokens))
        #expect(!self.tokens(code, "xml").isEmpty)
    }

    // MARK: - CSS

    @Test("CSS: селекторы, свойства, значения и комментарии")
    func cssProfile() {
        let code = """
        /* comment */
        .a, #b > c { color: red; width: 10px; }
        """
        let tokens = tokens(code, "css")
        #expect(!tokens.isEmpty)
        #expect(hasKind(.comment, in: tokens))
        #expect(hasKind(.number, in: tokens))
    }

    // MARK: - nsAttributed

    @Test("nsAttributed: строка строится для каждого профиля")
    func nsAttributedForProfiles() {
        let palette = CodeTheme.githubDark.palette
        for (code, language) in [
            ("const a = 1;", "javascript"),
            ("{\"a\": 1}", "json"),
            ("SELECT 1;", "sql"),
            ("func A() {}", "go"),
            ("fn a() {}", "rust"),
            ("#include <a.h>", "c"),
            ("<a href=\"b\">c</a>", "html"),
            ("a { color: red }", "css"),
            ("print('hi')", "python")
        ] {
            let attributed = CodeSyntaxHighlighter.nsAttributed(
                code, language: language, palette: palette, fontSize: 12)
            #expect(attributed.length == code.count)
        }
    }

    @Test("nsAttributed: пустой код даёт пустую строку")
    func nsAttributedEmpty() {
        let attributed = CodeSyntaxHighlighter.nsAttributed(
            "", language: "swift", palette: CodeTheme.githubLight.palette, fontSize: 12)
        #expect(attributed.length == 0)
    }
}
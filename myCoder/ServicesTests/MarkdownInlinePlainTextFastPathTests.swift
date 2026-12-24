import Foundation
import Testing
@testable import MyCoderServices

@Suite("Inline markdown plain-text presentation")
struct MarkdownInlinePlainTextFastPathTests {
    @Test("Marker-free Unicode and whitespace remain exactly the original text",
          arguments: ["", "plain words", " \t\n\r\n", "Пример текста", "日本語とไทย", "👩🏽‍💻 e\u{301}", "one\u{00A0}two\u{2028}three"])
    func plainTextIsUnchanged(source: String) {
        let expected: [MarkdownInlineToken] = source.isEmpty ? [] : [.text(source)]
        #expect(legacyPlainOnly(source) == expected)
        #expect(MarkdownInlineParser.parse(source) == expected)
        #expect(MarkdownInlineParser.resolveLaTeXSymbols(source) == source)
    }

    @Test("Every existing markup family still reaches the ordinary parser")
    func syntaxRemainsVisible() {
        #expect(MarkdownInlineParser.parse("**bold**") == [.bold("bold")])
        #expect(MarkdownInlineParser.parse("*italic*") == [.italic("italic")])
        #expect(MarkdownInlineParser.parse("_italic_") == [.italic("italic")])
        #expect(MarkdownInlineParser.parse("`code`") == [.code("code")])
        let url = "https://example.invalid"
        #expect(MarkdownInlineParser.parse("[label](" + url + ")") == [.link("label", url)])
        #expect(MarkdownInlineParser.parse(url) == [.link(url, url)])
        #expect(MarkdownInlineParser.parse("\\alpha") == [.text("α")])
        #expect(MarkdownInlineParser.parse("\\(x^2\\)") == [.mathInline("x²")])
        #expect(MarkdownInlineParser.parse("\\[x^2\\]") == [.mathInline("x²")])
        #expect(MarkdownInlineParser.parse("$x^2$") == [.mathInline("x²")])
        for text in ["*", "word_identifier", "`", "[", "\\", "$5", "note: ordinary", "\\\u{301}alpha"] {
            #expect(legacyPlainOnly(text) != nil)
            #expect(MarkdownInlineParser.parse(text) == legacyPlainOnly(text))
        }
    }

    @Test("Report old and new formatting work on exactly the same synthetic plain paragraph")
    func plainTextDiagnostic() {
        // No markup, real message, filesystem, renderer, system settings or
        // timing of input construction. Alternate order, diagnostic only.
        let text = String(repeating: "Synthetic ordinary prose with Unicode Пример текста 日本語 👩🏽‍💻\n",
                          count: 4_000)
        let expected: [MarkdownInlineToken] = [.text(text)]
        let clock = ContinuousClock()
        for sample in 0..<4 {
            for before in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
                let start = clock.now
                let result: [MarkdownInlineToken]?
                if before {
                    result = legacyPlainOnly(text)
                } else {
                    result = MarkdownInlineParser.parse(text)
                }
                let elapsed = start.duration(to: clock.now)
                #expect(result == expected)
                print("P01_INLINE_PLAIN sample=\(sample + 1) variant=\(before ? "before" : "after") duration=\(elapsed)")
            }
        }
    }

    /// Covers only inputs with no old-parser matches. This performs all
    /// previous symbol replacements and each previous search on that input;
    /// a match means the test's marker-free premise was wrong, not a pass.
    private func legacyPlainOnly(_ source: String) -> [MarkdownInlineToken]? {
        let processed = legacyResolveSymbols(source)
        if processed.isEmpty { return [] }
        let patterns = [
            #"`(.+?)`"#,
            #"\*\*(.+?)\*\*"#,
            #"(?<!\*)\*([^*\n]+?)\*(?!\*)|(?<![A-Za-z0-9_])_([^_\n]+?)_(?![A-Za-z0-9_])"#,
            #"(?<!!)\[([^\]\n]+)\]\(([^()\s]+)\)"#,
            #"\\\(([^\n)]+?)\)"#,
            #"\\\[([^\n\[\]]+?)\]"#,
            #"\$([^\$\n]+?)\$"#,
            #"https?://[^\s)\]]+"#,
        ]
        var hasToken = false
        for pattern in patterns {
            if processed.range(of: pattern, options: .regularExpression) != nil {
                hasToken = true
            }
        }
        return hasToken ? nil : [.text(processed)]
    }

    /// Exact old symbol-replacement loop, limited to test-only comparison.
    private func legacyResolveSymbols(_ s: String) -> String {
        let symbols = [
            "\\rightarrow": "→",
            "\\leftarrow": "←",
            "\\Rightarrow": "⇒",
            "\\Leftarrow": "⇐",
            "\\leftrightarrow": "↔",
            "\\implies": "⟹",
            "\\approx": "≈",
            "\\neq": "≠",
            "\\le": "≤",
            "\\ge": "≥",
            "\\alpha": "α",
            "\\beta": "β",
            "\\gamma": "γ",
            "\\delta": "δ",
            "\\epsilon": "ε",
            "\\theta": "θ",
            "\\lambda": "λ",
            "\\mu": "μ",
            "\\pi": "π",
            "\\sigma": "σ",
            "\\phi": "φ",
            "\\omega": "ω",
            "\\infty": "∞",
            "\\sum": "∑",
            "\\int": "∫",
            "\\nabla": "∇",
            "\\partial": "∂"
        ]
        var result = s
        for (latex, unicode) in symbols {
            result = result.replacingOccurrences(of: latex, with: unicode)
        }
        return result
    }
}

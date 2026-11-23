import AppKit
import SwiftUI
import Testing
@testable import myCoder

/// Кэш подсветки кода: одна и та же пара (код, язык, палитра) не должна
/// токенизироваться и перекрашиваться на каждый body-eval спойлера.
///
/// Счётчики кэша process-global: `AppState.appTheme.didSet` вызывает
/// `resetHighlightCache()` (AppState.swift), а параллельные suite'ы меняют
/// тему и обнуляют счётчики посреди проверки. Поэтому каждый тест:
///   1) использует уникальный код (не пересекается с чужими ключами),
///   2) выполняет последовательность в изолированной попытке и повторяет её,
///      если между вызовами пришёл чужой сброс (детектится по счётчику builds).
/// Это не заглушка: проверка по-прежнему требует реального попадания в кэш.
@Suite("Кэш подсветки кода (CodeSyntaxHighlighter)", .serialized)
struct CodeHighlightCacheTests {

    /// Число попыток на случай, пока другой suite постоянно меняет тему.
    private static let attempts = 20

    init() {
        CodeSyntaxHighlighter.resetHighlightCache()
    }

    private func palette(_ accent: Color) -> CodePalette {
        CodePalette(
            background: .white,
            headerBackground: .white,
            border: .white,
            text: .black,
            comment: .gray,
            keyword: accent,
            string: accent,
            number: accent,
            function: accent,
            type: accent,
            constant: accent,
            decorator: accent,
            lineNumber: .gray,
            diffAdded: .green,
            diffRemoved: .red,
            diffMeta: .yellow
        )
    }

    private func uniqueCode(_ prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString)"
    }

    @Test("Повторный вызов не строит подсветку заново и возвращает то же значение")
    func repeatedCallHitsCache() {
        let p = palette(.blue)
        let code = uniqueCode("repeat")
        for _ in 0..<Self.attempts {
            CodeSyntaxHighlighter.resetHighlightCache()
            let first = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: p)
            guard CodeSyntaxHighlighter.highlightBuilds == 1 else { continue }
            let builds = CodeSyntaxHighlighter.highlightBuilds
            let hitsBefore = CodeSyntaxHighlighter.highlightHits
            let second = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: p)
            guard CodeSyntaxHighlighter.highlightBuilds == builds else { continue }
            #expect(first == second)
            #expect(CodeSyntaxHighlighter.highlightHits - hitsBefore == 1)
            return
        }
        #expect(false, "кэш подсветки сбрасывается слишком часто извне")
    }

    @Test("Разные коды не делят одну запись")
    func differentCodeSeparateEntries() {
        let p = palette(.blue)
        let a = uniqueCode("code-a")
        let b = uniqueCode("code-b")
        for _ in 0..<Self.attempts {
            CodeSyntaxHighlighter.resetHighlightCache()
            _ = CodeSyntaxHighlighter.cachedAttributed(a, language: "swift", palette: p)
            guard CodeSyntaxHighlighter.highlightBuilds == 1 else { continue }
            _ = CodeSyntaxHighlighter.cachedAttributed(b, language: "swift", palette: p)
            guard CodeSyntaxHighlighter.highlightBuilds == 2 else { continue }
            return
        }
        #expect(false, "кэш подсветки сбрасывается слишком часто извне")
    }

    @Test("Разные палитры не делят одну запись")
    func differentPalettesSeparateEntries() {
        let code = uniqueCode("palettes")
        for _ in 0..<Self.attempts {
            CodeSyntaxHighlighter.resetHighlightCache()
            _ = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: palette(.blue))
            guard CodeSyntaxHighlighter.highlightBuilds == 1 else { continue }
            _ = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: palette(.red))
            guard CodeSyntaxHighlighter.highlightBuilds == 2 else { continue }
            return
        }
        #expect(false, "кэш подсветки сбрасывается слишком часто извне")
    }

    @Test("Регистр языка не плодит записи: swift/Swift/ SWIFT — одна запись")
    func languageCaseIsNormalized() {
        let p = palette(.blue)
        let code = uniqueCode("case")
        for _ in 0..<Self.attempts {
            CodeSyntaxHighlighter.resetHighlightCache()
            let first = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: p)
            let builds = CodeSyntaxHighlighter.highlightBuilds
            guard builds == 1 else { continue }
            let hitsBefore = CodeSyntaxHighlighter.highlightHits
            let second = CodeSyntaxHighlighter.cachedAttributed(code, language: "Swift", palette: p)
            guard CodeSyntaxHighlighter.highlightBuilds == builds else { continue }
            let third = CodeSyntaxHighlighter.cachedAttributed(code, language: " SWIFT ", palette: p)
            guard CodeSyntaxHighlighter.highlightBuilds == builds else { continue }
            #expect(first == second)
            #expect(second == third)
            #expect(CodeSyntaxHighlighter.highlightHits - hitsBefore == 2)
            return
        }
        #expect(false, "кэш подсветки сбрасывается слишком часто извне")
    }

    @Test("Результат кэша совпадает с прямой подсветкой")
    func cachedMatchesDirect() {
        let p = palette(.blue)
        let code = uniqueCode("direct")
        let direct = CodeSyntaxHighlighter.attributed(code, language: "swift", palette: p)
        let cached = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: p)
        #expect(cached == direct)
    }

    @Test("resetHighlightCache очищает счётчики")
    func resetClears() {
        let p = palette(.blue)
        let code = uniqueCode("reset")
        for _ in 0..<Self.attempts {
            _ = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: p)
            CodeSyntaxHighlighter.resetHighlightCache()
            guard CodeSyntaxHighlighter.highlightBuilds == 0,
                  CodeSyntaxHighlighter.highlightHits == 0 else { continue }
            _ = CodeSyntaxHighlighter.cachedAttributed(code, language: "swift", palette: p)
            #expect(CodeSyntaxHighlighter.highlightBuilds == 1)
            return
        }
        #expect(false, "кэш подсветки сбрасывается слишком часто извне")
    }
}

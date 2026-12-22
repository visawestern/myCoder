import AppKit
import Foundation
import SwiftUI

extension CodeSyntaxHighlighter {

    /// Upper bound on retained blocks. This is a cache size, not a memory
    /// fuse: one chat screen shows far fewer code blocks than this, and the
    /// LRU order drops the coldest entry first.
    package static let highlightCacheLimit = 512
    private static let highlightCache = CodeHighlightCache(capacity: highlightCacheLimit)

    /// Highlighted attributed string, reused when the exact same block was
    /// highlighted before.
    ///
    /// - Parameters:
    ///   - code: verbatim fence body, byte-for-byte as shown.
    ///   - language: fence language identifier (may be empty).
    ///   - palette: resolved code palette; a different palette is a different
    ///     entry because the colours are baked into the result.
    /// - Returns: the same value `attributed(_:language:palette:)` produces.
    /// - Side effects: bumps `highlightHits` on a hit, `highlightBuilds` on a
    ///   miss, and may evict the oldest entry when the cache is full.
    /// - Input: `code` — String, `language` — String, `palette` — CodePalette
    /// - Output: AttributedString
    /// - What: Highlighted attributed string, reused when the exact same block was highlighted before.
    /// - Dependencies: `CodePalette`, `AttributedString`, `CodeHighlightKey`, `CodeHighlightCache`
    package static func cachedAttributed(
        _ code: String,
        language: String,
        palette: CodePalette
    ) -> AttributedString {
        // Нормализация языка: `swift`, `Swift` и ` SWIFT ` — один ключ
        // кэша (одна и та же подсветка).
        let normalizedLanguage = language
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let key = CodeHighlightKey(
            code: code,
            language: normalizedLanguage,
            palette: paletteSignature(palette)
        )

        return highlightCache.value(for: key) { attributed(code, language: language, palette: palette) }
    }

    /// Number of highlighted blocks served from memory since the last reset.
    package static var highlightHits: Int { highlightCache.hits }

    /// Number of full highlight passes completed in the current cache generation.
    package static var highlightBuilds: Int { highlightCache.builds }

    /// Drops every cached block and zeroes both counters. Used by tests and
    /// after a theme change that makes old palettes unreachable.
    /// - Input: none.
    /// - Output: none.
    /// - What: retires all entries and in-flight builds from the former theme.
    /// - Dependencies: CodeHighlightCache.reset.
    package static func resetHighlightCache() {
        highlightCache.reset()
    }

    /// Stable textual fingerprint of a palette.
    ///
    /// `Color` is `Equatable` but not `Hashable`, so the cache key carries the
    /// resolved sRGB components of every slot. Two palettes that render
    /// identically therefore share an entry, and a real colour change always
    /// produces a different key.
    /// - Input: `palette` — CodePalette
    /// - Output: String
    /// - What: Stable textual fingerprint of a palette.
    /// - Dependencies: `CodePalette`, `Color`
    private static func paletteSignature(_ palette: CodePalette) -> String {
        let slots: [Color] = [
            palette.background, palette.headerBackground, palette.border,
            palette.text, palette.comment, palette.keyword, palette.string,
            palette.number, palette.function, palette.type, palette.constant,
            palette.decorator, palette.lineNumber, palette.diffAdded,
            palette.diffRemoved, palette.diffMeta
        ]
        return slots.map(componentSignature).joined(separator: ",")
    }

    /// Comma-free `r/g/b/a` signature of one colour, rounded to 1/10000 so
    /// float noise cannot split an entry in two.
    /// - Input: `color` — Color
    /// - Output: String
    /// - What: Comma-free `r/g/b/a` signature of one colour, rounded to 1/10000 so float noise cannot split an entry in two.
    /// - Dependencies: `Color`, `NSColor`
    private static func componentSignature(_ color: Color) -> String {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else {
            return "?"
        }
        let values = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent]
        return values
            .map { String(format: "%.4f", Double($0)) }
            .joined(separator: "/")
    }
}

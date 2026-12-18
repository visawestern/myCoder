import Foundation
import AppKit
import SwiftUI

import MyCoderCore
import MyCoderStorage
package enum MarkdownAttributedStringBuilder {
    // MARK: - Render cache
    //
    // Building the attributed string is expensive (parser + regex + syntax
    // highlighting), and TextKit laying it out at a width is expensive again.
    // Both used to run on the main thread every time a lazy row materialized,
    // which is what made scrolling "stall" at the boundary of a big message.
    //
    // Two caches now sit in front of that work:
    //   * attributed strings, keyed by everything that changes the output;
    //   * measured heights, keyed by the same profile plus the layout width.
    //
    // Both are written from the main thread (row updates) and from a utility
    // task (prewarm), so every access is guarded by `cacheLock`. Eviction is
    // FIFO with a character budget: large chats cannot grow the cache without
    // bound, and an entry larger than the whole budget is still kept because
    // it is exactly the message the user is scrolling through.

    /// Snapshot every prose color from the explicit render profile. Reading
    /// mutable Color.mimo tokens here let an off-main prewarm mix themes and
    /// store that result under a key which only described isLightInterface.
    package struct InterfacePalette {
        package let muted: NSColor
        package let border: NSColor
        package let brand: NSColor
        package let thinking: NSColor

        package init(isLight: Bool) {
            // Exact Sci-Fi Light/Dark values from MiMoColors. That API exposes
            // only global theme-dependent getters, so it cannot be queried by
            // a renderer whose explicit profile may differ from global state.
            muted = NSColor(isLight
                ? Color(red: 0.28, green: 0.38, blue: 0.52)
                : Color(red: 0.431, green: 0.463, blue: 0.506))
            border = NSColor(isLight
                ? Color(red: 0.62, green: 0.74, blue: 0.88)
                : Color(red: 0.188, green: 0.212, blue: 0.239))
            // These design tokens are immutable and shared by both themes.
            brand = NSColor(Color.mimo.brand)
            thinking = NSColor(Color.mimo.thinking)
        }
    }

    package struct RenderKey: Hashable {
        package let text: String
        package let fontSize: CGFloat
        package let textColorRGBA: UInt32
        package let isLight: Bool
        package let lightTheme: String
        package let darkTheme: String
        package let codeFontSize: Int
        package let showLineNumbers: Bool
        package let wrapLongLines: Bool
        package let projectRoot: String?

        package init(text: String, fontSize: CGFloat, textColorRGBA: UInt32, isLight: Bool, lightTheme: String, darkTheme: String, codeFontSize: Int, showLineNumbers: Bool, wrapLongLines: Bool, projectRoot: String? = nil) {
            self.text = text
            self.fontSize = fontSize
            self.textColorRGBA = textColorRGBA
            self.isLight = isLight
            self.lightTheme = lightTheme
            self.darkTheme = darkTheme
            self.codeFontSize = codeFontSize
            self.showLineNumbers = showLineNumbers
            self.wrapLongLines = wrapLongLines
            self.projectRoot = projectRoot
        }
    }

    package struct HeightKey: Hashable {
        package let render: RenderKey
        package let width: CGFloat

        package init(render: RenderKey, width: CGFloat) {
            self.render = render
            self.width = width
        }
    }

    package static let cacheLock = NSLock()
    package static var cache: [RenderKey: NSAttributedString] = [:]
    package static var cacheOrder: [RenderKey] = []
    package static var cacheCharacters = 0
    /// C5 (2026-12-12): лента — вся сессия, без пагинации. 120 разметок и
    /// 300 высот вытеснялись за один проход по длинному чату, и прокрутка
    /// назад заново парсила и мерила текст на главном потоке. Память по-
    /// прежнему держит `maxCacheCharacters`.
    package static let maxCacheEntries = 800
    package static let maxCacheCharacters = 16_000_000

    package static var heightCache: [HeightKey: CGFloat] = [:]
    package static var heightOrder: [HeightKey] = []
    package static let maxHeightEntries = 4000

    package static var stats = MarkdownRenderStats()

    /// - Input: `color` — SwiftUI-цвет.
    /// - Output: упакованный RGBA (8 бит на канал).
    /// - What: конвертирует в sRGB и зажимает каналы в 0...1.
    /// - Dependencies: `NSColor`.
    package static func rgba(_ color: Color) -> UInt32 {
        let ns = NSColor(color).usingColorSpace(.sRGB)
        let r = UInt32(max(0, min(1, ns?.redComponent ?? 0)) * 255)
        let g = UInt32(max(0, min(1, ns?.greenComponent ?? 0)) * 255)
        let b = UInt32(max(0, min(1, ns?.blueComponent ?? 0)) * 255)
        let a = UInt32(max(0, min(1, ns?.alphaComponent ?? 1)) * 255)
        return (r << 24) | (g << 16) | (b << 8) | a
    }

    /// - Input: параметры рендера markdown.
    /// - Output: ключ кэша строк.
    /// - What: упаковывает все параметры, влияющие на результат, в `RenderKey`.
    /// - Dependencies: `RenderKey`, `rgba`.
    package static func key(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings,
        isLightInterface: Bool
    ) -> RenderKey {
        RenderKey(
            text: text,
            fontSize: fontSize,
            textColorRGBA: rgba(textColor),
            isLight: isLightInterface,
            lightTheme: codeSettings.lightThemeName,
            darkTheme: codeSettings.darkThemeName,
            codeFontSize: codeSettings.fontSize,
            showLineNumbers: codeSettings.showLineNumbers,
            wrapLongLines: codeSettings.wrapLongLines,
            projectRoot: projectRoot
        )
    }

    /// - Input: нет (использует общий кэш).
    /// - Output: нет.
    /// - What: удаляет старейшие записи, пока не уложится в лимиты по числу и символам.
    /// - Dependencies: `cache`, `cacheOrder`, `cacheCharacters`, `maxCacheEntries`, `maxCacheCharacters`; вызывать под `cacheLock`.
    package static func evictIfNeededLocked() {
        while (cache.count > maxCacheEntries || cacheCharacters > maxCacheCharacters),
              cacheOrder.count > 1 {
            let victim = cacheOrder.removeFirst()
            if let removed = cache.removeValue(forKey: victim) {
                cacheCharacters -= removed.length
            }
        }
    }

    /// Build from cache when possible. Identical output to `build`.
}

/// Builds the attributed string of a markdown message and measures its height.
/// Live counters for the markdown render and layout caches.
///
/// A scrolling stall has exactly two expensive candidates on the main thread:
/// parsing a message into an attributed string, and TextKit laying that string
/// out at the current width. Guessing between them is not acceptable, so the
/// counters are exposed through `GET /api/markdown-perf` and verified with a
/// real scroll pass.
package struct MarkdownRenderStats: Equatable {
    package var cacheHits = 0
    package var cacheMisses = 0
    package var buildCount = 0
    package var buildTotalMilliseconds = 0.0
    package var buildMaxMilliseconds = 0.0
    package var prewarmRuns = 0
    package var prewarmBuilt = 0
    package var heightHits = 0
    package var heightMisses = 0
    package var heightTotalMilliseconds = 0.0
    package var heightMaxMilliseconds = 0.0
    package var cacheEntries = 0
    package var cacheCharacters = 0
    package var heightEntries = 0
    package var nsViewUpdates = 0
    package var sizeThatFitsCalls = 0

    package var dictionary: [String: Any] {
        [
            "cacheHits": cacheHits,
            "cacheMisses": cacheMisses,
            "buildCount": buildCount,
            "buildTotalMs": (buildTotalMilliseconds * 1000).rounded() / 1000,
            "buildMaxMs": (buildMaxMilliseconds * 1000).rounded() / 1000,
            "prewarmRuns": prewarmRuns,
            "prewarmBuilt": prewarmBuilt,
            "heightHits": heightHits,
            "heightMisses": heightMisses,
            "heightTotalMs": (heightTotalMilliseconds * 1000).rounded() / 1000,
            "heightMaxMs": (heightMaxMilliseconds * 1000).rounded() / 1000,
            "cacheEntries": cacheEntries,
            "cacheCharacters": cacheCharacters,
            "heightEntries": heightEntries,
            "nsViewUpdates": nsViewUpdates,
            "sizeThatFitsCalls": sizeThatFitsCalls
        ]
    }
}

extension NSAttributedString.Key {
    package static let chatFilePath = NSAttributedString.Key("com.mycoder.chatFilePath")
}

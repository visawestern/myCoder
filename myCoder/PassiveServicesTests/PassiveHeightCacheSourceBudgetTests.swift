import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices

/// Uses only synthetic text keys and an explicit palette/height measurement;
/// no app, actual Markdown rendering, provider, DB or profile.
@MainActor
@Suite("Passive height cache source memory budget", .serialized)
struct PassiveHeightCacheSourceBudgetTests {
    @Test("Large exact height keys obey a source-byte budget, keep recent hits and clear both counts")
    func boundedSourceKeys() {
        typealias Cache = MarkdownAttributedStringBuilder
        Cache.clearCaches()
        defer { Cache.clearCaches() }
        let budget = Cache.maxHeightTextUTF8Bytes
        // Both inputs are independently valid but cannot fit together.
        let old = String(repeating: "a", count: budget / 2 + 1)
        let recent = String(repeating: "b", count: budget / 2 + 1)
        var measured = 0

        func height(_ text: String, width: CGFloat = 480, result: CGFloat) -> CGFloat {
            Cache.cachedMeasuredHeight(
                text: text, fontSize: 14, textColor: .white,
                projectRoot: nil, codeSettings: CodeDisplaySettings(),
                isLightInterface: false, width: width, appThemeOverride: .dark
            ) {
                measured += 1
                return result
            }
        }

        #expect(height(old, result: 11) == 11)
        #expect(height(old, result: 99) == 11)
        #expect(measured == 1)
        #expect(height(recent, result: 22) == 22)
        let full = Cache.heightCacheOccupancy()
        #expect(full.entries == 1 && full.orderedEntries == 1)
        #expect(full.sourceTextUTF8Bytes == recent.utf8.count)
        #expect(full.sourceTextUTF8Bytes <= budget)
        #expect(height(recent, result: 99) == 22)
        #expect(height(old, result: 33) == 33)
        #expect(measured == 3)

        // A single enormous source still measures correctly, but cannot
        // monopolize the cache. Skip admission without flushing valid keys.
        let oversized = String(repeating: "c", count: budget + 1)
        let before = Cache.heightCacheOccupancy()
        #expect(height(oversized, result: 44) == 44)
        #expect(height(oversized, result: 55) == 55)
        #expect(height(old, result: 99) == 33)
        #expect(measured == 5)
        let after = Cache.heightCacheOccupancy()
        #expect(after.entries == before.entries && after.orderedEntries == before.orderedEntries)
        #expect(after.sourceTextUTF8Bytes == before.sourceTextUTF8Bytes)

        // Ordinary Unicode and exact fractional widths retain their semantics.
        let short = "small 🌳"
        #expect(height(short, width: 480, result: 66) == 66)
        #expect(height(short, width: 480.25, result: 77) == 77)
        #expect(height(short, width: 480.25, result: 99) == 77)
        #expect(height(short, width: 480, result: 99) == 66)
        let final = Cache.heightCacheOccupancy()
        #expect(final.entries == 3 && final.orderedEntries == 3)
        #expect(final.sourceTextUTF8Bytes == old.utf8.count + 2 * short.utf8.count)
        Cache.clearCaches()
        let cleared = Cache.heightCacheOccupancy()
        #expect(cleared.entries == 0 && cleared.orderedEntries == 0 && cleared.sourceTextUTF8Bytes == 0)
    }
}

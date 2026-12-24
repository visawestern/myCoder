import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices

/// A synthetic in-process fixture: explicit colors and theme, heading-only
/// Markdown (no file link lookup), and a deterministic measure closure. Uses
/// the real reconstructible caches and does not initialize the app or its DB.
@MainActor
@Suite("D01 rendering cache eviction", .serialized)
struct D01RenderingCacheEvictionTests {
    @Test("Clear removes already-warm render and height entries; the same profile rebuilds")
    func warmRenderAndHeightAreEvicted() {
        let marker = UUID().uuidString
        let text = "# Cache fixture \(marker)"
        let settings = CodeDisplaySettings()
        func render() -> NSAttributedString {
            MarkdownAttributedStringBuilder.cachedBuild(
                text: text, fontSize: 14, textColor: .white,
                projectRoot: nil, codeSettings: settings,
                isLightInterface: false, appThemeOverride: .dark
            )
        }

        var measurements = 0
        func height(_ candidate: CGFloat) -> CGFloat {
            MarkdownAttributedStringBuilder.cachedMeasuredHeight(
                text: text, fontSize: 14, textColor: .white,
                projectRoot: nil, codeSettings: settings,
                isLightInterface: false, width: 480,
                appThemeOverride: .dark
            ) {
                measurements += 1
                return candidate
            }
        }

        // Require a real warm hit before clearing. Keep the old render alive
        // so a subsequent allocation cannot masquerade as the same identity.
        let before = render()
        #expect(before.string.contains(marker))
        #expect(render() === before)
        #expect(height(37) == 37)
        #expect(height(41) == 37)
        #expect(measurements == 1)

        MarkdownAttributedStringBuilder.clearCaches()

        let after = render()
        #expect(after !== before)
        #expect(after.isEqual(to: before))
        #expect(render() === after)
        #expect(height(59) == 59)
        #expect(height(63) == 59)
        #expect(measurements == 2)
    }
}

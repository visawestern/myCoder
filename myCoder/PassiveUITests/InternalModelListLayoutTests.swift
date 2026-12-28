import AppKit
import Testing
import MyCoderUI

@Suite("Internal model picker viewport")
struct InternalModelListLayoutTests {
    @Test("A collapsed provider reserves four rows with room for padding and gaps",
          arguments: [0.85, 1.0, 1.15, 1.3, 1.5, 2.0])
    @MainActor
    func collapsed(scale: Double) {
        let layout = InternalModelListLayout.self
        let font = NSFont.monospacedSystemFont(ofSize: InterfaceTypography.scaled(11, scale: scale), weight: .semibold)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        let height = layout.height(models: 1, providers: 1, scale: scale)
        #expect(height - 2 * layout.inset - 3 * layout.spacing >= 4 * (lineHeight + 10))
        #expect(layout.height(models: 2, providers: 1, scale: scale) == height)
        #expect(layout.height(models: 10_000, providers: 30, scale: scale) == 360)
    }
}

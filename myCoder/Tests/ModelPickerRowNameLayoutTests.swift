import AppKit
import SwiftUI
import Testing
@testable import MyCoderUI

@MainActor
@Suite("Native model picker name layout")
struct ModelPickerRowNameLayoutTests {
    @Test("Long model names wrap even with a one-line height proposal")
    func longNamesWrap() {
        let title = "Long synthetic model name with many distinct wrapping words"
        for selected in [false, true] {
            let wide = height(title, width: 600, selected: selected)
            let short = height("Short", width: 96, selected: selected)
            let narrow = height(title, width: 96, selected: selected)
            #expect(short > 0)
            #expect(abs(wide - short) < 1)
            #expect(narrow >= 2 * short)
        }
    }

    private func height(_ name: String, width: CGFloat, selected: Bool) -> CGFloat {
        _ = NSApplication.shared
        return NSHostingView(rootView: ModelNameShortProposal(width: width) {
            ModelPickerRowName(name: name, isSelected: selected, foreground: .black)
        }).fittingSize.height
    }
}

/// Applies the short proposal for measurement only, without a window or rendering.
private struct ModelNameShortProposal: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: 12)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
}

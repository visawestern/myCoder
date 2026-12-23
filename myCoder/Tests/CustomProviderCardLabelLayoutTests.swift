import AppKit
import SwiftUI
import Testing
@testable import MyCoderUI

@MainActor
@Suite("Native custom provider card label layout")
struct CustomProviderCardLabelLayoutTests {
    private let name = String(repeating: "Example provider ", count: 12)
    private let address = "https://example.invalid/" + String(repeating: "long/path/", count: 12)

    private func height<V: View>(_ label: V, width: CGFloat) -> CGFloat {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: NarrowLabelProposal(width: width) { label })
        return host.fittingSize.height
    }

    @Test("A narrow provider name stays one line")
    func nameStaysOneLine() {
        let wide = height(CustomProviderCardLabel.name(name), width: 4000)
        let narrow = height(CustomProviderCardLabel.name(name), width: 90)
        let unbounded = height(Text(name).interfaceFont(size: 14, weight: .semibold), width: 90)
        #expect(wide > 0)
        #expect(abs(narrow - wide) < 1)
        #expect(unbounded > wide * 2)
    }

    @Test("A narrow provider address stays one line")
    func addressStaysOneLine() {
        let wide = height(CustomProviderCardLabel.address(address), width: 4000)
        let narrow = height(CustomProviderCardLabel.address(address), width: 90)
        let unbounded = height(Text(address).interfaceFont(size: 11, design: .monospaced), width: 90)
        #expect(wide > 0)
        #expect(abs(narrow - wide) < 1)
        #expect(unbounded > wide * 2)
    }
}

private struct NarrowLabelProposal: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
}

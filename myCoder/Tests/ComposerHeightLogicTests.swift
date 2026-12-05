import Testing
import CoreGraphics
@testable import myCoder

@Suite("Composer max height")
struct ComposerHeightLogicTests {
    @Test("Unknown panel keeps the four-line floor")
    func unknownPanelUsesFloor() {
        #expect(ComposerHeightLogic.maxHeight(panelHeight: 0) == InputLayout.textMaxHeight)
    }

    @Test("Known panel gives the composer most of its height")
    func panelRelativeGrowth() {
        #expect(ComposerHeightLogic.maxHeight(panelHeight: 600) == 360)
        #expect(ComposerHeightLogic.maxHeight(panelHeight: 1000) == 600)
        #expect(ComposerHeightLogic.maxHeight(panelHeight: 1200) == 720)
    }

    @Test("Small panel never drops below the floor")
    func smallPanelKeepsFloor() {
        #expect(ComposerHeightLogic.maxHeight(panelHeight: 100) == InputLayout.textMaxHeight)
        #expect(ComposerHeightLogic.maxHeight(panelHeight: -50) == InputLayout.textMaxHeight)
    }
}

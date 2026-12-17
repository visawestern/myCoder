import Testing
import Foundation
@testable import MyCoderCore

@Suite("Положение консоли (владелец 17.12)")
struct ConsolePlacementTests {

    @Test("Переключение положений и иконок")
    func toggling() {
        #expect(ConsolePlacement.rightSidebar.toggled == .bottomPanel)
        #expect(ConsolePlacement.bottomPanel.toggled == .rightSidebar)
        #expect(ConsolePlacement.rightSidebar.toggleIcon == "arrow.down.to.line")
        #expect(ConsolePlacement.bottomPanel.toggleIcon == "arrow.right.to.line")
    }

    @Test("Оба положения имеют подпись и переживают сериализацию rawValue")
    func labelsAndRawValues() {
        for placement in ConsolePlacement.allCases {
            #expect(!placement.label.isEmpty)
            #expect(ConsolePlacement(rawValue: placement.rawValue) == placement)
        }
        #expect(ConsolePlacement(rawValue: "мусор") == nil)
    }
}

import Testing
@testable import myCoder

@MainActor
@Suite("Input Layout")
struct InputLayoutTests {
    
    @Test("Message input panel uses compact height budget")
    func compactHeightBudget() {
        #expect(InputLayout.textMaxHeight <= 88)
        #expect(InputLayout.textMinHeight >= 20)
        #expect(InputLayout.textLineLimit <= 5)
    }
    
    @Test("Centered card is wide enough for 20-char provider and 40-char model")
    func cardMaxWidth() {
        #expect(InputLayout.cardMaxWidth >= 680)
    }

    @Test("Model selector shows 40 characters without clipping")
    func modelSelectorWidth() {
        #expect(InputLayout.modelSelectorMaxWidth >= 280)
        #expect(InputLayout.modelSelectorMaxWidth <= InputLayout.cardMaxWidth / 2)
    }

    @Test("Composer selectors have a bounded width so long model names truncate")
    func composerSelectorWidthBounded() {
        #expect(InputLayout.composerSelectorMaxWidth <= 230)
        #expect(InputLayout.composerSelectorMaxWidth >= 120)
        #expect(InputLayout.composerSelectorMaxWidth <= InputLayout.cardMaxWidth / 2)
    }

    @Test("Compact single-line prompt uses tight height")
    func compactSingleLineHeight() {
        #expect(InputLayout.compactTextHeight == 36)
        #expect(InputLayout.compactTextHeight <= InputLayout.textMaxHeight)
    }
}

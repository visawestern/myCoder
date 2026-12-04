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
    
    @Test("Centered card is wide enough for two 20-char selectors")
    func cardMaxWidth() {
        #expect(InputLayout.cardMaxWidth >= 680)
    }

    @Test("Model selector has the same 20-character width as other selectors")
    func modelSelectorWidth() {
        #expect(InputLayout.modelSelectorMaxWidth == InputLayout.composerSelectorMaxWidth)
        #expect(InputLayout.modelSelectorMaxWidth == 160)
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

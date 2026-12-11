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

    @Test("Каждый селект тулбара имеет минимум под ~10 символов, и сумма влезает в карточку")
    func selectorMinimumsFitCard() {
        #expect(InputLayout.selectorMinWidth >= 80)
        #expect(InputLayout.compactSelectorMinWidth >= 64)
        #expect(InputLayout.iconSelectorMinWidth >= 32)
        // Худший случай тулбара: плюс, режим, доступ, контекст, маршрутизация,
        // провайдер, модель, вариант и кнопка отправки — с зазорами.
        let spacing = InputLayout.toolbarSpacing * 9
        let total = 20 + InputLayout.compactSelectorMinWidth + InputLayout.selectorMinWidth
            + InputLayout.iconSelectorMinWidth + InputLayout.selectorMinWidth * 3
            + InputLayout.selectorMinWidth + 28 + spacing
        #expect(total <= InputLayout.cardMaxWidth - 2 * InputLayout.cardContentPadding)
    }

    @Test("Allocated selector width: в карточке 680pt каждый селект шире минимума в 10 символов")
    func allocatedSelectorWidthFitsCard() {
        let inner = InputLayout.cardMaxWidth - 2 * InputLayout.cardContentPadding
        let wide = InputLayout.allocatedSelectorWidth(containerWidth: inner, textSelectorCount: 5)
        #expect(wide >= InputLayout.selectorMinWidth)
        #expect(wide <= InputLayout.composerSelectorMaxWidth)
        // Узкая карточка (пустой стейт): ширина ужимается пропорционально,
        // но не в ноль и не выше максимума.
        let narrow = InputLayout.allocatedSelectorWidth(containerWidth: 440, textSelectorCount: 5)
        #expect(narrow >= 56)
        #expect(narrow < InputLayout.selectorMinWidth)
        // Не измерено (0) — флор ~8 символов, не ноль.
        #expect(InputLayout.allocatedSelectorWidth(containerWidth: 0, textSelectorCount: 5) == 56)
        // Нет селектов — минимум по умолчанию.
        #expect(InputLayout.allocatedSelectorWidth(containerWidth: inner, textSelectorCount: 0)
            == InputLayout.selectorMinWidth)
    }

    @Test("Compact single-line prompt uses tight height")
    func compactSingleLineHeight() {
        #expect(InputLayout.compactTextHeight == 36)
        #expect(InputLayout.compactTextHeight <= InputLayout.textMaxHeight)
    }
}

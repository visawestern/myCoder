import Foundation
import Testing
@testable import MyCoderCore

/// S11 (owner 2026-12-12): кнопки нижнего тулбара не вылезают за границы
/// карточки ни на одном из трёх масштабов интерфейса.
struct ComposerToolbarLayoutTests {
    /// - Input: ширины от 520 до 2400pt, три масштаба, генерация вкл/выкл.
    /// - Output: сумма ширин элементов не больше ширины тулбара.
    /// - What: главное правило раскладки — ничего не за краем.
    /// - Dependencies: `ComposerToolbarLayout`, `AppSettings.Zoom`.
    @Test("Тулбар помещается на всех масштабах и ширинах")
    func toolbarFitsAllScales() {
        for zoom in AppSettings.Zoom.allCases {
            for width in stride(from: CGFloat(520), through: 2400, by: 40) {
                for loading in [false, true] {
                    let layout = ComposerToolbarLayout.make(
                        containerWidth: width, scale: zoom.fontScale,
                        secondaryCount: 5, hasParameters: true, isLoading: loading)
                    let total = layout.totalWidth(
                        scale: zoom.fontScale, secondaryCount: 5,
                        hasParameters: true, isLoading: loading)
                    #expect(total <= width + 0.5, "\(zoom) \(width) \(loading): \(total)")
                }
            }
        }
    }

    /// - Input: широкий и узкий тулбар.
    /// - Output: широкий — с метками, узкий — второстепенные иконками.
    /// - What: свёртка включается только когда меткам не хватает места.
    /// - Dependencies: `ComposerToolbarLayout.make`.
    @Test("Тесно — второстепенные селекты сворачиваются в иконки")
    func compactOnlyWhenNarrow() {
        let wide = ComposerToolbarLayout.make(
            containerWidth: 1400, scale: 1, secondaryCount: 5, hasParameters: false, isLoading: false)
        #expect(!wide.compactSecondary)
        #expect(wide.selectorWidth == InputLayout.composerSelectorMaxWidth)
        let narrow = ComposerToolbarLayout.make(
            containerWidth: 560, scale: 1.15, secondaryCount: 5, hasParameters: true, isLoading: true)
        #expect(narrow.compactSecondary)
        #expect(narrow.modelWidth >= ComposerToolbarLayout.minModelWidth * 1.15)
    }

    /// - Input: ширина 0 (ещё не измерена).
    /// - Output: широкий режим с потолками по масштабу.
    /// - What: первый кадр не сворачивает селекты зря.
    /// - Dependencies: `ComposerToolbarLayout.make`.
    @Test("Неизмеренная ширина — широкий режим")
    func unmeasuredWidthIsWide() {
        let layout = ComposerToolbarLayout.make(
            containerWidth: 0, scale: 0.85, secondaryCount: 4, hasParameters: false, isLoading: false)
        #expect(!layout.compactSecondary)
        #expect(layout.selectorWidth == InputLayout.composerSelectorMaxWidth * 0.85)
    }
}

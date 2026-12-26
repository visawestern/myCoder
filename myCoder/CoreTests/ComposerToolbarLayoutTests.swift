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

    /// - Input: the default composer at 100% with parameters and tools.
    /// - Output: the route, provider and model each get a readable label.
    /// - What: the routing mode no longer shares a column with the model ID.
    /// - Dependencies: ComposerToolbarLayout, InputLayout.
    @Test("На обычной ширине видны три подписи, в том числе во время ответа")
    func separateChips() {
        for loading in [false, true] {
            let layout = ComposerToolbarLayout.make(
                containerWidth: InputLayout.cardMaxWidth - 2 * InputLayout.toolbarHorizontalPadding,
                scale: 1, secondaryCount: 4, hasParameters: true, isLoading: loading)
            #expect(!layout.wraps)
            #expect(!layout.compactRouting && !layout.compactProvider)
            #expect(layout.routingWidth >= 90)
            #expect(layout.providerWidth >= 120)
            #expect(layout.modelWidth >= 90)
        }
        let withProjectPanel = ComposerToolbarLayout.make(
            containerWidth: 610, scale: 1, secondaryCount: 4, hasParameters: true, isLoading: true)
        #expect(!withProjectPanel.compactRouting && !withProjectPanel.compactProvider)
        #expect(withProjectPanel.modelWidth >= 82)
    }

    /// - Input: both routing modes, widths down to 360pt, three zoom levels.
    /// - Output: space for all real controls, including variant, tools and stop.
    /// - What: the narrowest layouts wrap rather than overlap the send button.
    /// - Dependencies: ComposerToolbarModelControls, ComposerToolbarLayout.
    @Test("Меню помещаются при любом наборе инструментов и в режиме по ролям")
    func actualControlGroupsFit() {
        for mode in [ModelRoutingMode.single, .perRole] {
            for variant in [true, false] {
                let controls = ComposerToolbarModelControls(
                    mode: mode, hasModelParameters: true, hasVariants: variant)
                for zoom in AppSettings.Zoom.allCases {
                    checkWidths(controls: controls, scale: zoom.fontScale)
                }
            }
        }
    }

    /// - Input: the actual center width with both side panels visible at 115%.
    /// - Output: even below a nominal two-row wrap, controls fit within the center.
    /// - What: minimum 900pt window minus 260/420pt sidebar, 300pt projects, two dividers
    ///   and 28pt of horizontal composer padding leaves 310/150pt for the toolbar.
    /// - Dependencies: ComposerToolbarLayout, ComposerToolbarModelControls.
    @Test("Минимальное окно с двумя панелями не обрезает кнопки композера")
    func minimumWindowFitsWithBothPanels() {
        let controls = ComposerToolbarModelControls(mode: .single, hasModelParameters: true, hasVariants: true)
        let cases: [(width: CGFloat, separatesSend: Bool, scrollsLeading: Bool, scrollsModels: Bool)] = [
            (150, true, true, true),
            (310, true, false, false),
            (360, false, false, false)
        ]
        for entry in cases {
            let scale: CGFloat = 1.15
            let count = controls.secondarySelectorCount + 2
            let layout = ComposerToolbarLayout.make(
                containerWidth: entry.width, scale: scale, secondaryCount: count,
                hasParameters: controls.hasParameters, isLoading: true, hasVariant: true)
            let total = layout.totalWidth(
                scale: scale, secondaryCount: count,
                hasParameters: controls.hasParameters, isLoading: true, hasVariant: true)
            #expect(total <= entry.width + 0.5, "width \(entry.width), total \(total)")
            #expect(layout.wraps)
            #expect(layout.separatesSendActions == entry.separatesSend)
            #expect(layout.scrollsLeadingControls == entry.scrollsLeading)
            #expect(layout.scrollsModelControls == entry.scrollsModels)
        }
    }

    private func checkWidths(controls: ComposerToolbarModelControls, scale: CGFloat) {
        let count = controls.secondarySelectorCount + 2
        let variant = controls.ordered.contains(.variant)
        for width in stride(from: CGFloat(360), through: 960, by: 10) {
            let layout = ComposerToolbarLayout.make(
                containerWidth: width, scale: scale, secondaryCount: count,
                hasParameters: controls.hasParameters, isLoading: true,
                routingUsesModelWidth: controls.routingUsesModelWidth, hasVariant: variant)
            let total = layout.totalWidth(scale: scale, secondaryCount: count,
                hasParameters: controls.hasParameters, isLoading: true, hasVariant: variant)
            #expect(total <= width + 0.5, "scale \(scale), width \(width), total \(total)")
            if controls.routingUsesModelWidth {
                #expect(!layout.compactRouting)
                #expect(layout.modelWidth == 0 && layout.providerWidth == 0)
            } else {
                #expect(layout.modelWidth >= ComposerToolbarLayout.minModelWidth * scale)
            }
        }
    }
}

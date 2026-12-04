import Testing
import CoreGraphics
@testable import myCoder

@Suite("Вкладки в строке заголовка окна")
struct NativeTitlebarTabsTests {
    @Test("полоса занимает строку за «светофором»; «+» закреплена в её начале")
    func stripWidth() {
        let actual = TitlebarTabsLogic.stripWidth(windowWidth: 1200)
        let expected: CGFloat = 1200 - TitlebarTabsLogic.trafficLightsInset
            - TitlebarTabsLogic.toolbarTrailingInset
        #expect(actual == expected)
        // Очень узкое окно: хотя бы одна вкладка и закреплённая «+».
        #expect(TitlebarTabsLogic.stripWidth(windowWidth: 100)
                == TitlebarTabsLogic.controlsReserve + TitlebarTabsLogic.minTabWidth)
        // Прокручиваемая часть всегда меньше полосы на величину «+».
        #expect(TitlebarTabsLogic.tabsViewportWidth(available: actual)
                == actual - TitlebarTabsLogic.controlsReserve)
    }

    @Test("вкладки делят строку поровну в пределах [min, max]")
    func tabWidth() {
        #expect(TitlebarTabsLogic.tabWidth(available: 1000, count: 2) == TitlebarTabsLogic.maxTabWidth)
        #expect(TitlebarTabsLogic.tabWidth(available: 900, count: 5) == 180)
        // Много вкладок — не сжимаются ниже минимума, полоса прокручивается.
        #expect(TitlebarTabsLogic.tabWidth(available: 900, count: 30) == TitlebarTabsLogic.minTabWidth)
        #expect(TitlebarTabsLogic.tabWidth(available: 900, count: 0) == TitlebarTabsLogic.maxTabWidth)
        // Ширина считается максимум по 10 видимым вкладкам: 11-я и дальше
        // не ужимают первые десять, а уезжают в прокрутку.
        let tenWide = TitlebarTabsLogic.tabWidth(available: 1400, count: 10)
        let fifteenWide = TitlebarTabsLogic.tabWidth(available: 1400, count: 15)
        #expect(tenWide == fifteenWide)
    }

    @Test("буква аватара: первая буква/цифра, заглавная; пустое имя — точка")
    func initial() {
        #expect(TitlebarTabsLogic.initial(of: "myCoder") == "M")
        #expect(TitlebarTabsLogic.initial(of: "  терминал") == "Т")
        #expect(TitlebarTabsLogic.initial(of: "_42-app") == "4")
        #expect(TitlebarTabsLogic.initial(of: "   ") == "•")
        #expect(TitlebarTabsLogic.initial(of: "") == "•")
    }

    @Test("цвет аватара стабилен для id и лежит в палитре")
    func colorIndex() {
        let a = TitlebarTabsLogic.colorIndex(for: "/Users/me/projects/a", paletteCount: 6)
        #expect(a == TitlebarTabsLogic.colorIndex(for: "/Users/me/projects/a", paletteCount: 6))
        #expect((0..<6).contains(a))
        let long = String(repeating: "я", count: 10_000)
        #expect((0..<6).contains(TitlebarTabsLogic.colorIndex(for: long, paletteCount: 6)))
        #expect(TitlebarTabsLogic.colorIndex(for: "x", paletteCount: 0) == 0)
    }

    @Test("карусель никогда не шире доступной строки и держит стрелки внутри")
    func carouselFitsAvailableWidth() {
        for count in 0...30 {
            for start in [0, 1, 5, 12] {
                let layout = TitlebarTabsLogic.carouselLayout(
                    windowWidth: 1_200, count: count, start: start)
                #expect(layout.totalWidth <= TitlebarTabsLogic.stripWidth(windowWidth: 1_200) + 0.5,
                        "count=\(count) start=\(start)")
                #expect(layout.tabWidth >= TitlebarTabsLogic.minTabWidth - 0.001)
                #expect(layout.visibleCount <= min(count, TitlebarTabsLogic.tabsPerRowLimit))
                #expect(layout.visibleCount >= min(count, 1))
                #expect(layout.hasOverflow == (count > layout.visibleCount))
                #expect(layout.controlsWidth == TitlebarTabsLogic.controlsReserve
                        + (layout.showsArrows ? TitlebarTabsLogic.carouselArrowWidth * 2 : 0))
                // Сумма контролов и вьюпорта тоже не выходит за строку.
                #expect(layout.totalWidth <=
                        layout.controlsWidth + layout.viewportWidth + 0.5)
            }
        }
    }

    @Test("узкая полоса сжимает viewport, а не выталкивает контролы за край")
    func carouselHandlesNarrowWindows() {
        let layout = TitlebarTabsLogic.carouselLayout(
            windowWidth: 240, count: 20, start: 0)
        let strip = TitlebarTabsLogic.stripWidth(windowWidth: 240)
        #expect(layout.totalWidth <= strip + 0.5)
        #expect(layout.viewportWidth >= TitlebarTabsLogic.minTabWidth)
        #expect(layout.tabWidth >= TitlebarTabsLogic.minTabWidth)
    }

    @Test("стрелки листают окно по странице и раскрывают выбранную вкладку")
    func carouselPagingAndReveal() {
        // Широкое окно: видны все 10, шаг — 9 (одна вкладка остаётся для
        // контекста), стрелки появляются только при переполнении.
        let wide = TitlebarTabsLogic.carouselLayout(
            windowWidth: 1_600, count: 20, start: 0)
        #expect(wide.visibleCount == 10)
        #expect(wide.pageStep == 9)
        #expect(wide.showsArrows)
        #expect(!wide.canPageBack)
        #expect(wide.canPageForward)
        let lastPage = TitlebarTabsLogic.carouselLayout(
            windowWidth: 1_600, count: 20, start: 10)
        #expect(!lastPage.canPageForward)
        // 1200pt: десять вкладок по 120pt не помещаются — карусель честно
        // показывает меньше и даёт стрелки вместо исчезновения полосы.
        let narrower = TitlebarTabsLogic.carouselLayout(
            windowWidth: 1_200, count: 10, start: 0)
        #expect(narrower.visibleCount < 10)
        #expect(narrower.visibleCount >= 1)
        #expect(narrower.showsArrows)
        // Сдвиг за правый край зажимается к последнему полному окну.
        #expect(TitlebarTabsLogic.carouselWindow(count: 20, limit: 10, start: 18).start == 10)
        #expect(TitlebarTabsLogic.carouselStartToReveal(
            selected: 17, count: 20, limit: 10, currentStart: 0) == 8)
        #expect(TitlebarTabsLogic.carouselStartToReveal(
            selected: 17, count: 20, limit: 10, currentStart: 8) == 8)
        #expect(TitlebarTabsLogic.carouselStartToReveal(
            selected: 2, count: 20, limit: 10, currentStart: 8) == 2)
    }

    @Test("разделитель только между двумя невыделенными вкладками")
    func separators() {
        // 4 вкладки, выбрана вторая (index 1): | после 0 нет, после 1 нет, после 2 есть, после 3 нет.
        let shown = (0..<4).map {
            TitlebarTabsLogic.showsSeparator(after: $0, selectedIndex: 1, count: 4)
        }
        #expect(shown == [false, false, true, false])
        #expect(TitlebarTabsLogic.showsSeparator(after: 0, selectedIndex: nil, count: 2))
        #expect(!TitlebarTabsLogic.showsSeparator(after: 0, selectedIndex: nil, count: 1))
    }
}

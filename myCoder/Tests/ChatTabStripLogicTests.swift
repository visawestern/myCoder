import Testing
import Foundation
@testable import myCoder

@Suite("Вкладки чатов в строке заголовка")
struct ChatTabStripLogicTests {
    private func tab(_ id: String, _ title: String = "t", _ dir: String = "/p") -> ChatTab {
        ChatTab(id: id, title: title, directory: dir)
    }

    private func pinned(_ tab: ChatTab) -> ChatTab {
        var copy = tab
        copy.isPinned = true
        return copy
    }

    @Test("открытие: новый чат в конец, уже открытый не дублируется, но обновляется")
    func open() {
        var tabs = ChatTabStripLogic.open([], tab("a"))
        tabs = ChatTabStripLogic.open(tabs, tab("b"))
        #expect(tabs.map(\.id) == ["a", "b"])
        tabs = ChatTabStripLogic.open(tabs, tab("a", "Переименован"))
        #expect(tabs.map(\.id) == ["a", "b"])
        #expect(tabs[0].title == "Переименован")
    }

    @Test("закрытие выбранной: правая соседка, иначе левая, иначе ничего")
    func closeSelected() {
        let tabs = ["a", "b", "c"].map { tab($0) }
        #expect(ChatTabStripLogic.close(tabs, id: "b", selectedID: "b").nextSelectedID == "c")
        #expect(ChatTabStripLogic.close(tabs, id: "c", selectedID: "c").nextSelectedID == "b")
        let last = ChatTabStripLogic.close([tab("a")], id: "a", selectedID: "a")
        #expect(last.tabs.isEmpty)
        #expect(last.nextSelectedID == nil)
    }

    @Test("закрытие невыбранной или чужой вкладки не меняет выбор")
    func closeOther() {
        let tabs = ["a", "b", "c"].map { tab($0) }
        let result = ChatTabStripLogic.close(tabs, id: "a", selectedID: "c")
        #expect(result.tabs.map(\.id) == ["b", "c"])
        #expect(result.nextSelectedID == nil)
        let missing = ChatTabStripLogic.close(tabs, id: "zzz", selectedID: "a")
        #expect(missing.tabs == tabs)
        #expect(missing.nextSelectedID == nil)
    }

    @Test("подпись: живой заголовок важнее сохранённого, пустой — заглушка")
    func displayTitle() {
        #expect(ChatTabStripLogic.displayTitle(tab("a", "old"), liveTitle: "new") == "new")
        #expect(ChatTabStripLogic.displayTitle(tab("a", "old"), liveTitle: nil) == "old")
        #expect(ChatTabStripLogic.displayTitle(tab("a", "  "), liveTitle: nil) == "New chat")
    }

    @Test("сохранение: round-trip, повреждённые данные и дубли не ломают полосу")
    func persistence() {
        let tabs = [tab("a", "A", "/x"), tab("b", "B", ChatSession.standaloneProjectKey)]
        #expect(ChatTabStripLogic.decode(ChatTabStripLogic.encode(tabs)) == tabs)
        #expect(ChatTabStripLogic.decode(nil).isEmpty)
        #expect(ChatTabStripLogic.decode(Data("not json".utf8)).isEmpty)
        let duplicated = ChatTabStripLogic.encode([tab("a"), tab("a"), tab("b")])
        #expect(ChatTabStripLogic.decode(duplicated).map(\.id) == ["a", "b"])
    }

    @Test("проект чата находится по папке; чат без проекта — nil")
    func projectLookup() {
        let projects = [Workspace(id: "/Users/me/a", name: "a", path: "/Users/me/a", tasks: []),
                        Workspace(id: "/Users/me/b", name: "b", path: "/Users/me/b", tasks: [])]
        #expect(ChatTabStripLogic.project(forDirectory: "/Users/me/b", in: projects)?.name == "b")
        #expect(ChatTabStripLogic.project(forDirectory: "/Users/me/b/", in: projects)?.name == "b")
        #expect(ChatTabStripLogic.project(forDirectory: ChatSession.standaloneProjectKey, in: projects) == nil)
        #expect(ChatTabStripLogic.project(forDirectory: "", in: projects) == nil)
        #expect(ChatTabStripLogic.project(forDirectory: "/elsewhere", in: projects) == nil)
    }

    @Test("закрыть справа: сама вкладка и левее остаются, правее уходят")
    func closeToRight() {
        let tabs = ["a", "b", "c", "d"].map { tab($0) }
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "b").map(\.id) == ["a", "b"])
        // Последняя — справа никого, список не меняется.
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "d").map(\.id) == ["a", "b", "c", "d"])
        // Чужой id ничего не ломает.
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "zzz").map(\.id) == ["a", "b", "c", "d"])
    }

    @Test("закрыть остальные оставляет только указанную вкладку")
    func closeAllExcept() {
        let tabs = ["a", "b", "c"].map { tab($0) }
        #expect(ChatTabStripLogic.closeAllExcept(tabs, id: "b").map(\.id) == ["b"])
        #expect(ChatTabStripLogic.closeAllExcept(tabs, id: "zzz").isEmpty)
    }

    @Test("Контекстное меню вкладки: состав действий как в браузере")
    func contextMenuActions() {
        // Нет вкладок — нечего закрывать.
        let none = TitlebarTabsLogic.contextMenuActions(tabs: [], index: 0)
        #expect(!none.closeTab && !none.closeOthers && !none.closeToRight && !none.closeToLeft && !none.closeAllUnpinned)
        // Одна вкладка: закрыть себя и «все незакреплённые» — можно,
        // «другие», «слева» и «справа» некому закрывать.
        let one = TitlebarTabsLogic.contextMenuActions(tabs: [tab("a")], index: 0)
        #expect(one.closeTab && !one.closeOthers && !one.closeToRight && !one.closeToLeft && one.closeAllUnpinned)
        // Средняя из трёх: справа и слева есть кого закрывать.
        let middle = TitlebarTabsLogic.contextMenuActions(tabs: [tab("a"), tab("b"), tab("c")], index: 1)
        #expect(middle.closeTab && middle.closeOthers && middle.closeToRight && middle.closeToLeft && middle.closeAllUnpinned)
        // Последняя: справа никого.
        let last = TitlebarTabsLogic.contextMenuActions(tabs: [tab("a"), tab("b"), tab("c")], index: 2)
        #expect(last.closeTab && last.closeOthers && !last.closeToRight && last.closeToLeft && last.closeAllUnpinned)
    }

    @Test("контекстное меню: закреплённые не закрываются массово")
    func contextMenuActionsPinnedAware() {
        let tabs = [pinned(tab("p")), tab("a"), tab("b")]
        // Клик по «a» (индекс 1): «слева» закреплена — нечего закрывать,
        // «другие» можно (там «b»), «все незакреплённые» можно (a и b).
        let actions = TitlebarTabsLogic.contextMenuActions(tabs: tabs, index: 1)
        #expect(actions.closeTab && actions.closeOthers && !actions.closeToLeft && actions.closeToRight && actions.closeAllUnpinned)
        // Одна закреплённая вкладка: массовые действия недоступны, «закрыть» — да.
        let onlyPinned = TitlebarTabsLogic.contextMenuActions(tabs: [pinned(tab("p"))], index: 0)
        #expect(onlyPinned.closeTab && !onlyPinned.closeOthers && !onlyPinned.closeToLeft
                && !onlyPinned.closeToRight && !onlyPinned.closeAllUnpinned)
    }

    @Test("карусель: окно видимых вкладок зажато и листается")
    func carouselWindowPaging() {
        // 20 вкладок, лимит 10: окна листаются, сдвиг не уходит за границы.
        #expect(TitlebarTabsLogic.carouselWindow(count: 20, limit: 10, start: 0) == (0, 10))
        #expect(TitlebarTabsLogic.carouselWindow(count: 20, limit: 10, start: 5) == (5, 15))
        // Сдвиг за правый край зажимается к последнему полному окну.
        #expect(TitlebarTabsLogic.carouselWindow(count: 20, limit: 10, start: 99) == (10, 20))
        // Отрицательный сдвиг — к началу.
        #expect(TitlebarTabsLogic.carouselWindow(count: 20, limit: 10, start: -3) == (0, 10))
        // Меньше вкладок, чем лимит — всё видно, стрелки не нужны.
        #expect(TitlebarTabsLogic.carouselWindow(count: 4, limit: 10, start: 0) == (0, 4))
        #expect(TitlebarTabsLogic.carouselWindow(count: 0, limit: 10, start: 0) == (0, 0))
        // Стрелки: в начале нельзя назад, в конце — вперёд.
        #expect(!TitlebarTabsLogic.carouselCanPageBack(start: 0))
        #expect(TitlebarTabsLogic.carouselCanPageBack(start: 3))
        #expect(TitlebarTabsLogic.carouselCanPageForward(start: 0, count: 20, limit: 10))
        #expect(!TitlebarTabsLogic.carouselCanPageForward(start: 10, count: 20, limit: 10))
        #expect(!TitlebarTabsLogic.carouselCanPageForward(start: 0, count: 5, limit: 10))
    }

    @Test("карусель: выбранная вкладка доводится до видимой")
    func carouselRevealSelected() {
        // Выбранная уже видна — сдвиг не трогаем.
        #expect(TitlebarTabsLogic.carouselStartToReveal(selected: 3, count: 20, limit: 10, currentStart: 0) == 0)
        // Выбранная справа за окном — окно заканчивается ею.
        #expect(TitlebarTabsLogic.carouselStartToReveal(selected: 12, count: 20, limit: 10, currentStart: 0) == 3)
        // Выбранная слева за окном — окно начинается с неё.
        #expect(TitlebarTabsLogic.carouselStartToReveal(selected: 2, count: 20, limit: 10, currentStart: 8) == 2)
        // Меньше вкладок, чем лимит — всегда с начала.
        #expect(TitlebarTabsLogic.carouselStartToReveal(selected: 2, count: 4, limit: 10, currentStart: 0) == 0)
    }

    @Test("карусель: видно максимум 10 вкладок, остальное — прокрутка")
    func carouselViewport() {
        // Полоса 1400pt, закреплённая «+» — 28pt.
        let available: CGFloat = 1400
        let viewport = TitlebarTabsLogic.tabsViewportWidth(available: available)
        #expect(viewport == available - TitlebarTabsLogic.controlsReserve)
        // 15 вкладок: ширина считается по 10 видимым, а не по 15.
        let width = TitlebarTabsLogic.tabWidth(available: viewport, count: 15)
        #expect(width == TitlebarTabsLogic.tabWidth(available: viewport, count: 10))
        // Видимая часть не шире прокручиваемой области, и вкладки не уже min.
        let visible = min(15, TitlebarTabsLogic.tabsPerRowLimit)
        let scrollWidth = min(viewport, CGFloat(visible) * (width + 1))
        #expect(scrollWidth <= viewport)
        #expect(width >= TitlebarTabsLogic.minTabWidth)
    }
}

@Suite("Закреплённые вкладки")
struct ChatTabPinLogicTests {
    private func tab(_ id: String, pinned: Bool = false) -> ChatTab {
        ChatTab(id: id, title: id, directory: "/p/\(id)", isPinned: pinned)
    }

    @Test("закрепление переносит вкладку за последнюю закреплённую")
    func pinMovesTab() {
        var tabs = [tab("a"), tab("b"), tab("c"), tab("d")]
        tabs = tabs.withToggledPin("c")
        #expect(tabs.map(\.id) == ["c", "a", "b", "d"])
        #expect(tabs[0].isPinned)
        // Второе закрепление встаёт ПОСЛЕ первой, а не перед ней.
        tabs = tabs.withToggledPin("d")
        #expect(tabs.map(\.id) == ["c", "d", "a", "b"])
        // Открепление: вкладка встаёт первой из незакреплённых.
        tabs = tabs.withToggledPin("c")
        #expect(tabs.map(\.id) == ["d", "c", "a", "b"])
        #expect(!tabs[1].isPinned)
        // Чужой id ничего не меняет.
        #expect(tabs.withToggledPin("zzz").map(\.id) == tabs.map(\.id))
    }

    @Test("open() вставляет новую закреплённую за закреплёнными, а не в конец")
    func openPinnedInsertion() {
        var tabs = [tab("p", pinned: true), tab("a")]
        tabs = ChatTabStripLogic.open(tabs, tab("q", pinned: true))
        #expect(tabs.map(\.id) == ["p", "q", "a"])
        // Открытие уже открытой вкладки не дублирует и не двигает без нужды.
        let again = ChatTabStripLogic.open(tabs, tab("q", pinned: true))
        #expect(again.map(\.id) == ["p", "q", "a"])
    }

    @Test("закрыть справа/слева не трогает закреплённые и возвращает соседку")
    func closeSidesRespectPins() {
        let tabs = [tab("p", pinned: true), tab("a"), tab("b"), tab("c")]
        // Слева от b — закреплённая p и незакреплённая a; p выживает.
        #expect(ChatTabStripLogic.closeTabsToTheLeft(tabs, id: "b").map(\.id) == ["p", "b", "c"])
        // Справа от a — b; закреплённой справа нет.
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "b").map(\.id) == ["p", "a", "b"])
        // Закрыть слева от первой — ничего не меняется.
        #expect(ChatTabStripLogic.closeTabsToTheLeft(tabs, id: "p").map(\.id) == ["p", "a", "b", "c"])
        // С выбором: выбранная «a» закрыта — следующая выжившая справа («b»).
        let result = ChatTabStripLogic.closeToLeft(tabs, id: "b", selectedID: "a")
        #expect(result.tabs.map(\.id) == ["p", "b", "c"])
        #expect(result.nextSelectedID == "b")
    }

    @Test("«закрыть остальные» и «закрыть все» сохраняют закреплённые")
    func bulkCloseKeepsPinned() {
        let tabs = [tab("p1", pinned: true), tab("a"), tab("p2", pinned: true), tab("b"), tab("c")]
        // Нормализованный вид сначала: закреплённые подряд.
        let normalized = ChatTabStripLogic.normalizedPinned(tabs)
        #expect(normalized.map(\.id) == ["p1", "p2", "a", "b", "c"])
        // Закрыть остальные кроме «b»: остаются p1, p2 и b.
        #expect(ChatTabStripLogic.closeAllExcept(normalized, id: "b").map(\.id) == ["p1", "p2", "b"])
        // Закрыть все: остаются только закреплённые.
        #expect(ChatTabStripLogic.closeUnpinned(normalized).map(\.id) == ["p1", "p2"])
    }

    @Test("закрытие массово переносит выбор на ближайшую выжившую")
    func bulkCloseSelection() {
        let tabs = [tab("p", pinned: true), tab("a"), tab("b"), tab("c")]
        // Закрыли все незакреплённые; выбрана «b» → переход на закреплённую.
        let closed = ChatTabStripLogic.closeUnpinned(tabs, selectedID: "b")
        #expect(closed.tabs.map(\.id) == ["p"])
        #expect(closed.nextSelectedID == "p")
        // Выбранная выживает («a» не выбрана; выбираем «p» — она выживает).
        let kept = ChatTabStripLogic.closeUnpinned(tabs, selectedID: "p")
        #expect(kept.nextSelectedID == nil)
        // Выживших нет вовсе (закреплённых нет) → nil — выбор сбрасывается выше по коду.
        let none = ChatTabStripLogic.closeUnpinned([tab("a")], selectedID: "a")
        #expect(none.tabs.isEmpty)
        #expect(none.nextSelectedID == nil)
    }

    @Test("«закрыть остальные» возвращает следующую активную, если выбранная ушла")
    func closeOthersSelection() {
        let tabs = [tab("p", pinned: true), tab("a"), tab("b"), tab("c")]
        // Оставляем «a»; выбранная «c» закрывается → ближайшая выжившая — «a».
        let result = ChatTabStripLogic.closeOthers(tabs, keepID: "a", selectedID: "c")
        #expect(result.tabs.map(\.id) == ["p", "a"])
        #expect(result.nextSelectedID == "a")
        // Оставляем «c»; выбранная «a» закрывается → справа ближайшая выжившая — «c».
        let result2 = ChatTabStripLogic.closeOthers(tabs, keepID: "c", selectedID: "a")
        #expect(result2.tabs.map(\.id) == ["p", "c"])
        #expect(result2.nextSelectedID == "c")
    }

    @Test("ближайшая выжившая: сначала справа, потом слева")
    func nearestSurvivingOrder() {
        let before = [tab("a"), tab("b"), tab("c"), tab("d"), tab("e")]
        let surviving = [tab("a"), tab("d")]
        // Индекс b (1): справа первым выживает d.
        #expect(ChatTabStripLogic.nearestSurviving(before, surviving: surviving, from: 1) == "d")
        // Удаляем d тоже: справа никого, слева — a.
        #expect(ChatTabStripLogic.nearestSurviving(before, surviving: [tab("a")], from: 3) == "a")
        // Ничего не выжило → nil.
        #expect(ChatTabStripLogic.nearestSurviving(before, surviving: [], from: 2) == nil)
    }

    @Test("стек недавно закрытых: дедупликация, потолок, порядок")
    func recentlyClosedStack() {
        var stack: [ChatTab] = []
        for i in 0..<12 { stack = ChatTabStripLogic.pushRecentlyClosed(stack, tab("t\(i)")) }
        #expect(stack.count == ChatTabStripLogic.maxRecentlyClosed)
        #expect(stack.first?.id == "t2")   // старые вытеснены
        #expect(stack.last?.id == "t11")
        // Повторное закрытие того же id поднимает его наверх без дублей.
        stack = ChatTabStripLogic.pushRecentlyClosed(stack, tab("t5"))
        #expect(stack.last?.id == "t5")
        #expect(stack.filter { $0.id == "t5" }.count == 1)
    }

    @Test("кодирование «недавно закрытых» и закрепления: round-trip и старый формат")
    func pinPersistenceRoundTrip() throws {
        let pinnedTab = tab("p", pinned: true)
        let data = try #require(ChatTabStripLogic.encode([pinnedTab]))
        let decoded = ChatTabStripLogic.decode(data)
        #expect(decoded.count == 1)
        #expect(decoded[0].isPinned)
        // Старый формат без isPinned читается как незакреплённый.
        let legacy = Data(#"[{"id":"a","title":"A","directory":"/p"}]"#.utf8)
        let legacyDecoded = ChatTabStripLogic.decode(legacy)
        #expect(legacyDecoded == [ChatTab(id: "a", title: "A", directory: "/p", isPinned: false)])
        // Вставка вернувшейся вкладки: позиция зажата, закреплённая — в префикс.
        let base = [tab("p", pinned: true), tab("a"), tab("b")]
        #expect(ChatTabStripLogic.inserting(base, tab("x"), at: 99).map(\.id) == ["p", "a", "b", "x"])
        let repin = ChatTabStripLogic.inserting(base, tab("x", pinned: true), at: 2)
        #expect(repin.map(\.id) == ["p", "x", "a", "b"])
    }
}

private extension Array where Element == ChatTab {
    /// Удобство для тестов: переключить закрепление по id.
    func withToggledPin(_ id: String) -> [ChatTab] {
        ChatTabStripLogic.togglePin(self, id: id)
    }
}

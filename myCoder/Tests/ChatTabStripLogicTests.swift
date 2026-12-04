import Testing
import Foundation
@testable import myCoder

@Suite("Вкладки чатов в строке заголовка")
struct ChatTabStripLogicTests {
    private func tab(_ id: String, _ title: String = "t", _ dir: String = "/p") -> ChatTab {
        ChatTab(id: id, title: title, directory: dir)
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
        let none = TitlebarTabsLogic.contextMenuActions(openTabCount: 0, index: 0)
        #expect(!none.closeTab && !none.closeOthers && !none.closeToRight && !none.closeAll)
        // Одна вкладка: закрыть себя и все — можно, «другие» и «справа» некому.
        let one = TitlebarTabsLogic.contextMenuActions(openTabCount: 1, index: 0)
        #expect(one.closeTab && !one.closeOthers && !one.closeToRight && one.closeAll)
        // Средняя из трёх: справа есть кого закрывать.
        let middle = TitlebarTabsLogic.contextMenuActions(openTabCount: 3, index: 1)
        #expect(middle.closeTab && middle.closeOthers && middle.closeToRight && middle.closeAll)
        // Последняя: справа никого. Меню считается по индексу вкладки под
        // правым кликом, а не по выбранной.
        let last = TitlebarTabsLogic.contextMenuActions(openTabCount: 3, index: 2)
        #expect(last.closeTab && last.closeOthers && !last.closeToRight && last.closeAll)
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

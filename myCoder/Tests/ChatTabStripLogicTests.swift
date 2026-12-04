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
}

@Suite("Уникализация имени нового чата")
struct ChatSessionNameLogicTests {
    @Test("Свободное имя используется как есть")
    func freeNameIsUsedAsIs() {
        #expect(ChatSessionNameLogic.uniqueTitle("New chat", among: ["привет", "планы"]) == "New chat")
    }

    @Test("Занятое имя получает номер впереди")
    func takenNameGetsPrefixNumber() {
        #expect(ChatSessionNameLogic.uniqueTitle("New chat", among: ["New chat"]) == "2. New chat")
        #expect(ChatSessionNameLogic.uniqueTitle(
            "New chat",
            among: ["New chat", "2. New chat"]
        ) == "3. New chat")
    }

    @Test("Пустое имя заменяется на «New chat»")
    func emptyNameFallsBack() {
        #expect(ChatSessionNameLogic.uniqueTitle("   ", among: []) == "New chat")
    }
}

@Suite("Набор действий вкладок как в браузере")
struct ChatTabMenuLogicTests {
    private func tab(_ id: String) -> ChatTab {
        ChatTab(id: id, title: "chat \(id)", directory: "/tmp")
    }

    @Test("Закрыть все кроме текущей")
    func closeAllExceptKeepsOne() {
        let tabs = [tab("a"), tab("b"), tab("c")]
        #expect(ChatTabStripLogic.closeAllExcept(tabs, keepID: "b").map(\.id) == ["b"])
        #expect(ChatTabStripLogic.closeAllExcept(tabs, keepID: "missing").isEmpty)
    }

    @Test("Защита от дубликатов открытой вкладки")
    func duplicateGuard() {
        let tabs = [tab("a"), tab("b")]
        #expect(ChatTabStripLogic.contains(tabs, id: "a"))
        #expect(!ChatTabStripLogic.contains(tabs, id: "c"))
    }

    @Test("Закрыть вкладки справа: убирает всё после указанной")
    func closeTabsToTheRight() {
        let tabs = [tab("a"), tab("b"), tab("c"), tab("d")]
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "b").map(\.id) == ["a", "b"])
        // От первой вкладки — остаётся только она.
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "a").map(\.id) == ["a"])
        // От последней — ничего не меняет.
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "d").map(\.id) == ["a", "b", "c", "d"])
        // Неизвестная вкладка — набор не трогаем.
        #expect(ChatTabStripLogic.closeTabsToTheRight(tabs, id: "zzz").map(\.id) == ["a", "b", "c", "d"])
    }

    @Test("Закрыть справа не трогает выбранный чат, если он слева")
    func closeTabsToTheRightKeepsSelectionLeftOfTab() {
        let tabs = [tab("a"), tab("b"), tab("c")]
        // Выбранная вкладка слева от закрываемой — выбор остаётся валидным.
        let result = ChatTabStripLogic.closeTabsToTheRight(tabs, id: "b")
        #expect(result.contains { $0.id == "a" })
    }
}

@Suite("Отступ строки чата в сайдбаре")
struct SidebarChatRowLayoutTests {
    @Test("Отступ ребёнка — ровно аватарка да зазор")
    func childIndentIsAvatarPlusGap() {
        #expect(SidebarChatRowLayout.childIndent
                == SidebarChatRowLayout.avatarSize + SidebarChatRowLayout.avatarSpacing)
        #expect(SidebarChatRowLayout.avatarSize == 28)
        #expect(SidebarChatRowLayout.avatarSpacing == 8)
    }
}

@Suite("Раскладка полосы вкладок чатов")
struct TitlebarTabsLayoutTests {
    @Test("До 10 вкладок — один ряд")
    func singleRowUpToLimit() {
        let layout = TitlebarTabsLogic.layout(available: 1400, count: 9)
        #expect(layout.rows == [9])
        #expect(layout.width >= TitlebarTabsLogic.minTabWidth)
        #expect(layout.width <= TitlebarTabsLogic.maxTabWidth)
    }

    @Test("Больше 10 вкладок — остаток вторым рядом")
    func overflowGoesToSecondRow() {
        let layout = TitlebarTabsLogic.layout(available: 1400, count: 23)
        #expect(layout.rows == [10, 10, 3])
        // 10 в ряд по 140 pt — comfortably выше минимума: второй ряд, а
        // не сжатые вкладки.
        #expect(layout.width == 140)
        #expect(layout.width >= TitlebarTabsLogic.minTabWidth)
    }

    @Test("Узкая строка тоже переносит, а не сжимает")
    func narrowWidthWraps() {
        let layout = TitlebarTabsLogic.layout(available: 500, count: 4)
        #expect(layout.rows == [4])
        // 4 вкладки в 500 pt → 125 pt каждая, всё ещё >= минимума.
        #expect(layout.width == 125)
    }

    @Test("Пустая полоса — нулевой ряд")
    func emptyStrip() {
        let layout = TitlebarTabsLogic.layout(available: 1400, count: 0)
        #expect(layout.rows.isEmpty)
    }

    @Test("Контекстное меню вкладки: состав действий как в браузере")
    func contextMenuActions() {
        // Нет вкладок — нечего закрывать.
        let none = TitlebarTabsLogic.contextMenuActions(openTabCount: 0, index: 0)
        #expect(!none.closeTab)
        #expect(!none.closeOthers)
        #expect(!none.closeToRight)
        #expect(!none.closeAll)
        // Одна вкладка: закрыть себя и все — можно, «другие» и «справа» некому.
        let one = TitlebarTabsLogic.contextMenuActions(openTabCount: 1, index: 0)
        #expect(one.closeTab)
        #expect(!one.closeOthers)
        #expect(!one.closeToRight)
        #expect(one.closeAll)
        // Средняя вкладка из трёх: справа есть кого закрывать.
        let middle = TitlebarTabsLogic.contextMenuActions(openTabCount: 3, index: 1)
        #expect(middle.closeTab)
        #expect(middle.closeOthers)
        #expect(middle.closeToRight, "справа есть вкладки — команда доступна")
        #expect(middle.closeAll)
        // Последняя вкладка: справа никого, остальное на месте.
        let last = TitlebarTabsLogic.contextMenuActions(openTabCount: 3, index: 2)
        #expect(last.closeTab)
        #expect(last.closeOthers)
        #expect(!last.closeToRight)
        #expect(last.closeAll)
    }

    @Test("Ширина прокручиваемой части оставляет место закреплённым кнопкам")
    func viewportReservesControlsSpace() {
        // Обычное окно: полоса минус «+» и «⋯» в начале панели.
        #expect(TitlebarTabsLogic.tabsViewportWidth(available: 1400) == 1400 - TitlebarTabsLogic.controlsReserve)
        // Узкая полоса не ужимается ниже одной вкладки.
        #expect(TitlebarTabsLogic.tabsViewportWidth(available: 60) == TitlebarTabsLogic.minTabWidth)
    }

    @Test("Видно максимум 10 вкладок, остальные уезжают в прокрутку")
    func firstTenTabsVisibleRestScroll() {
        let available = TitlebarTabsLogic.stripWidth(windowWidth: 1536)
        let viewport = TitlebarTabsLogic.tabsViewportWidth(available: available)
        let layout = TitlebarTabsLogic.layout(available: viewport, count: 14)
        let visible = layout.rows.first ?? 0
        #expect(visible == 10, "в ряду видно не больше 10 вкладок")
        #expect(layout.rows == [10, 4], "остальные 4 — за пределами видимой части")
        #expect(layout.width >= TitlebarTabsLogic.minTabWidth)
        // Видимая часть вписывается в прокручиваемую область, а кнопки
        // остаются за её пределами и не уезжают.
        let scrollWidth = min(viewport, CGFloat(visible) * (layout.width + 1))
        #expect(scrollWidth <= viewport)
        #expect(TitlebarTabsLogic.stripWidth(windowWidth: 1536)
                >= TitlebarTabsLogic.controlsReserve + scrollWidth)
    }

    @Test("Мало вкладок — ширина до максимума, прокрутки нет")
    func fewTabsTakeFullWidth() {
        let available = TitlebarTabsLogic.stripWidth(windowWidth: 1536)
        let viewport = TitlebarTabsLogic.tabsViewportWidth(available: available)
        let layout = TitlebarTabsLogic.layout(available: viewport, count: 5)
        #expect(layout.rows == [5])
        #expect(layout.width == TitlebarTabsLogic.maxTabWidth)
    }
}

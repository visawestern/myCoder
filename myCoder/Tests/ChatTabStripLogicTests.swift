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

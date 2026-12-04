import Testing
import Foundation
@testable import myCoder

/// Вкладка удалённого чата не должна висеть в строке заголовка до клика.
/// «Как сломать»: удаление из сайдбара/REST, архив, удаление пачкой или в
/// другом окне (вкладка осталась с прошлого запуска), недоступная БД.
@Suite("Вкладки удалённых чатов")
@MainActor
struct ChatTabDeletedChatTests {
    private func tab(_ id: String) -> ChatTab { ChatTab(id: id, title: id, directory: "standalone") }

    @Test("чистка: живой и найденный в БД остаются, точно удалённый уходит")
    func pruneKeepsKnownDropsDeleted() {
        let tabs = ["live", "stored", "gone"].map(tab)
        let pruned = ChatTabStripLogic.pruningDeleted(
            tabs,
            isLive: { $0 == "live" },
            existsInStore: { $0 == "stored" })
        #expect(pruned.map(\.id) == ["live", "stored"])
    }

    @Test("чистка: БД не ответила (nil) — вкладка не трогается")
    func pruneKeepsUnknown() {
        let tabs = ["a", "b"].map(tab)
        let pruned = ChatTabStripLogic.pruningDeleted(
            tabs, isLive: { _ in false }, existsInStore: { _ in nil })
        #expect(pruned.map(\.id) == ["a", "b"])
    }

    @Test("чистка: пустой список и порядок сохраняются")
    func pruneEmptyAndOrder() {
        #expect(ChatTabStripLogic.pruningDeleted([], isLive: { _ in false }, existsInStore: { _ in false }).isEmpty)
        let tabs = ["c", "a", "b"].map(tab)
        let pruned = ChatTabStripLogic.pruningDeleted(
            tabs, isLive: { _ in false }, existsInStore: { $0 != "a" })
        #expect(pruned.map(\.id) == ["c", "b"])
    }

    private func makeState() -> (AppState, UserDefaults) {
        let defaults = UserDefaults(suiteName: "chat-tab-deleted-\(UUID().uuidString)")!
        return (AppState(defaults: defaults), defaults)
    }

    @Test("удаление чата сразу закрывает его вкладку и сохраняет список")
    func deleteClosesTab() {
        let (state, defaults) = makeState()
        let keep = state.createStandaloneSession(title: "keep")
        let doomed = state.createStandaloneSession(title: "doomed")
        state.registerChatTab(for: keep)
        state.registerChatTab(for: doomed)
        #expect(state.openChatTabs.map(\.id) == [keep.id, doomed.id])

        state.deleteSessionInDatabaseUI(id: doomed.id)

        #expect(state.openChatTabs.map(\.id) == [keep.id])
        let saved = ChatTabStripLogic.decode(defaults.data(forKey: ChatTabStripLogic.defaultsKey))
        #expect(saved.map(\.id) == [keep.id])
    }

    @Test("удаление открытого чата: вкладка не возвращается после сброса выбора")
    func deleteSelectedDoesNotReRegister() {
        let (state, _) = makeState()
        let doomed = state.createStandaloneSession(title: "doomed")
        state.selectSession(doomed)
        state.registerChatTab(for: doomed)

        state.deleteSessionInDatabaseUI(id: doomed.id)

        #expect(!state.openChatTabs.contains { $0.id == doomed.id })
        #expect(state.selectedSession?.id != doomed.id)
    }

    @Test("архивирование чата закрывает его вкладку")
    func archiveClosesTab() {
        let (state, _) = makeState()
        let chat = state.createStandaloneSession(title: "archived")
        state.registerChatTab(for: chat)

        state.archiveSessionInDatabase(id: chat.id)

        #expect(!state.openChatTabs.contains { $0.id == chat.id })
    }

    @Test("архив из меню сайдбара (UI-путь) тоже закрывает вкладку")
    func archiveFromSidebarClosesTab() {
        let (state, _) = makeState()
        let chat = state.createStandaloneSession(title: "archived-ui")
        state.registerChatTab(for: chat)

        state.archiveSessionInDatabaseUI(id: chat.id)

        #expect(!state.openChatTabs.contains { $0.id == chat.id })
    }

    @Test("старт: вкладка чата, удалённого в прошлый раз, вычищается")
    func startupPrunesStaleTab() {
        let (state, defaults) = makeState()
        let alive = state.createStandaloneSession(title: "alive")
        state.openChatTabs = [ChatTab(id: alive.id, title: "alive", directory: "standalone"),
                              ChatTab(id: "deleted-\(UUID().uuidString)", title: "павпавы", directory: "standalone")]

        state.pruneDeletedChatTabs()

        #expect(state.openChatTabs.map(\.id) == [alive.id])
        let saved = ChatTabStripLogic.decode(defaults.data(forKey: ChatTabStripLogic.defaultsKey))
        #expect(saved.map(\.id) == [alive.id])
    }

    @Test("закрыть вкладки справа: чат остаётся, правые уходят и сохраняются")
    func closeTabsToTheRightViaAppState() {
        let (state, defaults) = makeState()
        let keep = state.createStandaloneSession(title: "keep")
        let right1 = state.createStandaloneSession(title: "right-1")
        let right2 = state.createStandaloneSession(title: "right-2")
        state.openChatTabs = [
            ChatTab(id: keep.id, title: "keep", directory: "standalone"),
            ChatTab(id: right1.id, title: "right-1", directory: "standalone"),
            ChatTab(id: right2.id, title: "right-2", directory: "standalone")
        ]

        state.closeTabsToTheRight(id: keep.id)

        #expect(state.openChatTabs.map(\.id) == [keep.id])
        let saved = ChatTabStripLogic.decode(defaults.data(forKey: ChatTabStripLogic.defaultsKey))
        #expect(saved.map(\.id) == [keep.id])
    }

    @Test("закрыть остальные: остаётся только указанная и сохраняется")
    func closeOthersViaAppState() {
        let (state, defaults) = makeState()
        let keep = state.createStandaloneSession(title: "keep")
        let other = state.createStandaloneSession(title: "other")
        state.openChatTabs = [
            ChatTab(id: keep.id, title: "keep", directory: "standalone"),
            ChatTab(id: other.id, title: "other", directory: "standalone")
        ]

        state.closeOtherChatTabs(keepID: keep.id)

        #expect(state.openChatTabs.map(\.id) == [keep.id])
        let saved = ChatTabStripLogic.decode(defaults.data(forKey: ChatTabStripLogic.defaultsKey))
        #expect(saved.map(\.id) == [keep.id])
    }
}

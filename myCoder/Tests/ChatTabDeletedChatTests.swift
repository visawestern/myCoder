import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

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
        let defaults = TestDefaults("chat-tab-deleted")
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

    @Test("Sidebar deletion cleans only its database and routing preferences", arguments: [false, true])
    func deleteCleansOnlyOwningDatabase(chatExists: Bool) throws {
        try #require(TestRunDetector.isRunningTests)
        let owner = DatabaseManager.createInMemory()
        let other = DatabaseManager.createInMemory()
        let a = AppState(defaults: TestDefaults("delete-owner"), databaseBridge: DatabaseBridge(db: owner))
        let b = AppState(defaults: TestDefaults("delete-other"), databaseBridge: DatabaseBridge(db: other))
        let id = "delete-scope-\(UUID().uuidString)"
        let project = ChatSession.standaloneProjectKey
        if chatExists {
            try owner.insertSession(id: id, projectId: project, title: "A", directory: project)
        }
        try other.insertSession(id: id, projectId: project, title: "B", directory: project)
        try ProjectTodoStore.saveItems([["content": "A checklist"]], projectPath: "",
                                       sessionID: id, isProjectless: true, database: owner)
        try ProjectTodoStore.saveItems([["content": "B checklist"]], projectPath: "",
                                       sessionID: id, isProjectless: true, database: other)

        let modelA = ModelAssignment(providerID: "fixture", modelID: "a")
        let modelB = ModelAssignment(providerID: "fixture", modelID: "b")
        let configA = ModelRoutingConfiguration(assignments: [.dispatch: modelA])
        let configB = ModelRoutingConfiguration(assignments: [.dispatch: modelB])
        a.modelRoutingStore.saveChat(configA, sessionID: id)
        b.modelRoutingStore.saveChat(configB, sessionID: id)
        a.recordRouteJournalEntry(TurnRouteJournalEntry(
            id: "a", sessionID: id, role: .dispatch, assignment: modelA,
            startedAt: Date(timeIntervalSince1970: 1), inputArtifacts: []))
        b.recordRouteJournalEntry(TurnRouteJournalEntry(
            id: "b", sessionID: id, role: .dispatch, assignment: modelB,
            startedAt: Date(timeIntervalSince1970: 1), inputArtifacts: []))
        a.loadModelRouting(projectRoot: "", sessionID: id)

        a.deleteSessionInDatabaseUI(id: id)

        #expect(try !owner.hasSession(id: id))
        #expect(try other.hasSession(id: id))
        let itemsA = ProjectTodoStore.loadItems(projectPath: "", sessionID: id,
                                               isProjectless: true, database: owner)
        let itemsB = ProjectTodoStore.loadItems(projectPath: "", sessionID: id,
                                               isProjectless: true, database: other)
        #expect(itemsA.first?["content"] as? String == (chatExists ? nil : "A checklist"))
        #expect(itemsB.first?["content"] as? String == "B checklist")
        #expect(a.modelRouteJournal.map(\.id) == (chatExists ? [] : ["a"]))
        #expect(a.modelRouteJournalStore.entries(sessionID: id).map(\.id) == (chatExists ? [] : ["a"]))
        #expect(b.modelRouteJournalStore.entries(sessionID: id).map(\.id) == ["b"])
        #expect(a.modelRoutingStore.chatConfiguration(sessionID: id) == (chatExists ? nil : configA))
        #expect(b.modelRoutingStore.chatConfiguration(sessionID: id) == configB)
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

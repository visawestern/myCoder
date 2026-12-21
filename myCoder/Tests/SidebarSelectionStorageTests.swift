import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite("Cached sidebar selection distinguishes an unavailable store from a deleted chat")
struct SidebarSelectionStorageTests {
    @Test("Sidebar click and its tab route preserve a persisted tab on an unavailable store",
          arguments: [false, true])
    func storageFailureIsRetryable(viaTab: Bool) throws {
        let db = DatabaseManager(inMemory: true)
        let connection = try #require(db.db)
        let bridge = DatabaseBridge(db: db)
        let defaults = TestDefaults("sidebar-selection-availability")
        let state = AppState(defaults: defaults, databaseBridge: bridge)
        let standalone = ChatSession.standaloneProjectKey
        let cached = ChatSession(id: "only-in-sidebar", title: "Cached", directory: standalone)
        let prior = ChatSession(id: "prior", title: "Prior", directory: standalone)
        let tab = ChatTab(id: cached.id, title: cached.title, directory: standalone)
        try db.insertSession(id: cached.id, projectId: standalone, title: cached.title, directory: standalone)
        state.selectedWorkspace = state.standaloneWorkspace
        state.selectedSession = prior
        state.sidebarProjectlessSessions = [cached]
        state.openChatTabs = [tab]
        state.persistChatTabs()
        let key = state.windowPersistence.key(.openChatTabs)
        let saved = defaults.data(forKey: key)

        func chooseCached() {
            if viaTab { state.selectChatTab(id: tab.id) }
            else { state.selectSession(cached) }
        }

        db.db = nil
        chooseCached()
        #expect(state.selectedSession?.id == prior.id)
        #expect(state.sidebarProjectlessSessions.map(\.id) == [cached.id])
        #expect(state.openChatTabs == [tab])
        #expect(defaults.data(forKey: key) == saved)
        #expect(state.shellActionNoticeTone == .warning)

        db.db = connection
        chooseCached()
        #expect(state.selectedSession?.id == cached.id)

        state.selectedSession = prior
        let deleted = try db.deleteSession(id: cached.id)
        try #require(deleted)
        chooseCached()
        #expect(state.selectedSession?.id == prior.id)
        #expect(state.sidebarProjectlessSessions.isEmpty && state.openChatTabs.isEmpty)
        #expect(ChatTabStripLogic.decode(defaults.data(forKey: key)).isEmpty)
        #expect(state.shellActionNoticeTone == .error)
    }
}

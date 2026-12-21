import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite("Titlebar tabs use the window's own chat database")
struct ChatTabStorageIsolationTests {
    @MainActor
    private struct Window {
        let bridge = DatabaseBridge(db: .createInMemory())
        let defaults = TestDefaults("chat-tab-storage")
        let state: AppState

        init() {
            state = AppState(defaults: defaults, databaseBridge: bridge)
        }

        func insert(_ tab: ChatTab) {
            bridge.createSession(id: tab.id, projectId: ChatSession.standaloneProjectKey,
                                 title: tab.title, directory: tab.directory)
        }
    }

    private func tab(_ label: String) -> ChatTab {
        ChatTab(id: "tab-fixture-\(UUID())", title: label, directory: ChatSession.standaloneProjectKey)
    }

    @Test("A persisted-only local tab can be selected; the other window cannot select it")
    func selectsStoredTabOnlyInItsOwner() throws {
        let owner = Window()
        let foreign = Window()
        let stored = tab("owner")
        owner.insert(stored)
        try #require(owner.bridge.sessionExistence(id: stored.id) == true)
        try #require(foreign.bridge.sessionExistence(id: stored.id) == false)
        try #require(owner.state.liveSession(forChatTab: stored.id) == nil)
        owner.state.openChatTabs = [stored]
        foreign.state.openChatTabs = [stored]

        owner.state.selectChatTab(id: stored.id)
        foreign.state.selectChatTab(id: stored.id)
        #expect(owner.state.selectedSession?.id == stored.id)
        #expect(owner.state.openChatTabs.map(\.id) == [stored.id])
        #expect(foreign.state.selectedSession == nil)
        #expect(foreign.state.openChatTabs.isEmpty)
    }

    @Test("Reopen skips the other window's newer stack entry and selects the local stored tab")
    func reopensOnlyLocalStoredTab() throws {
        let owner = Window()
        let foreign = Window()
        let local = tab("local")
        let elsewhere = tab("foreign")
        owner.insert(local)
        foreign.insert(elsewhere)
        try #require(owner.state.liveSession(forChatTab: local.id) == nil)
        try #require(owner.bridge.sessionExistence(id: elsewhere.id) == false)
        try #require(foreign.bridge.sessionExistence(id: elsewhere.id) == true)
        owner.state.recentlyClosedChatTabs = [local, elsewhere]

        owner.state.reopenClosedChatTab()

        #expect(owner.state.selectedSession?.id == local.id)
        #expect(owner.state.openChatTabs.map(\.id) == [local.id])
        #expect(owner.state.recentlyClosedChatTabs.isEmpty)
        #expect(foreign.state.selectedSession == nil)
    }

    @Test("Pruning both saved lists uses the correct database even when a tab ID exists in both")
    func prunesEachOwnersOpenAndClosedLists() {
        let first = Window()
        let second = Window()
        let both = tab("common id")
        let firstOnly = tab("first only")
        let secondOnly = tab("second only")
        let removed = tab("removed")
        first.insert(both)
        first.insert(firstOnly)
        second.insert(both)
        second.insert(secondOnly)
        for window in [first, second] {
            window.state.openChatTabs = [firstOnly, removed, both, secondOnly]
            window.state.recentlyClosedChatTabs = [both, secondOnly, removed, firstOnly]
            window.state.pruneDeletedChatTabs()
            window.state.pruneRecentlyClosedTabs()
        }

        for (window, owned) in [(first, firstOnly), (second, secondOnly)] {
            let expectedOpen = window.defaults.data(forKey: ChatTabStripLogic.defaultsKey)
            let expectedClosed = window.defaults.data(forKey: ChatTabStripLogic.recentlyClosedDefaultsKey)
            #expect(Set(window.state.openChatTabs.map(\.id)) == Set([owned.id, both.id]))
            #expect(window.state.recentlyClosedChatTabs.map(\.id) == [both.id, owned.id])
            #expect(ChatTabStripLogic.decode(expectedOpen) == window.state.openChatTabs)
            #expect(ChatTabStripLogic.decode(expectedClosed) == window.state.recentlyClosedChatTabs)
        }
    }

    @Test("A failed lookup preserves both the open tab and the next tab to reopen")
    func failedLookupKeepsTabsForRetry() throws {
        let window = Window()
        let open = tab("open")
        let closed = tab("closed")
        window.state.openChatTabs = [open]
        window.state.recentlyClosedChatTabs = [closed]
        window.bridge.db.db = nil
        try #require(window.bridge.sessionExistence(id: open.id) == nil)
        window.state.selectChatTab(id: open.id)
        #expect(window.state.openChatTabs == [open])
        #expect(window.state.recentlyClosedChatTabs == [closed])
        window.state.reopenClosedChatTab()
        #expect(window.state.openChatTabs == [open])
        #expect(window.state.recentlyClosedChatTabs == [closed])
    }

    @Test("When only this window's database is unavailable, pruning preserves its tabs")
    func unavailableStorageDoesNotDeleteTabs() throws {
        let unavailable = Window()
        let available = Window()
        let unknown = tab("unknown")
        unavailable.bridge.db.db = nil
        try #require(unavailable.bridge.sessionExistence(id: unknown.id) == nil)
        for window in [unavailable, available] {
            window.state.openChatTabs = [unknown]
            window.state.recentlyClosedChatTabs = [unknown]
            window.state.pruneDeletedChatTabs()
            window.state.pruneRecentlyClosedTabs()
        }
        #expect(unavailable.state.openChatTabs == [unknown])
        #expect(unavailable.state.recentlyClosedChatTabs == [unknown])
        #expect(available.state.openChatTabs.isEmpty)
        #expect(available.state.recentlyClosedChatTabs.isEmpty)
    }
}

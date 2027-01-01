import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Direct ordinary visible prepend scroll hook")
struct PassiveDirectPrependHookTests {
    private final class History: MessageHistoryBridging, Sendable {
        let rows: [Message]
        init(count: Int) {
            // Synthetic raw identities and inert reasoning only. No prose or
            // parts enter the profile-dependent markdown renderer.
            rows = (0..<count).map { Message(id: "fixture-\($0)", role: .assistant, content: "",
                reasoning: "Synthetic reasoning \($0)", isFinished: true) }
        }
        func loadMessageTail(sessionId: String, take: Int?) -> [Message] {
            take.map { Array(rows.suffix($0)) } ?? rows
        }
        func messageCount(sessionId: String) -> Int { rows.count }
        func userMessageCountBefore(sessionId: String, index: Int) -> Int { 0 }
        func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] { [] }
        func loadOlderPage(sessionId: String, beforeIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) {
            let start = max(0, beforeIndex - pageSize)
            return (Array(rows[start..<beforeIndex]), start > 0)
        }
        func loadNewerPage(sessionId: String, afterIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { ([], false) }
        func loadMessageWindow(sessionId: String, messageID: String, before: Int, after: Int) -> MessageWindow? { nil }
        func saveMessage(_ message: Message, sessionId: String) { Issue.record("Unexpected synthetic history write") }
        func deleteMessage(id: String) -> Bool { Issue.record("Unexpected synthetic history deletion"); return false }
    }

    enum Decision: CaseIterable, Sendable { case absent, fallback, handled }

    private func makeStore(_ history: History) -> MessageStore {
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer invocation") })
        return MessageStore(streamingWriter: writer, bridge: history,
            initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false), initialAppTheme: .dark)
    }

    @Test("Only the exact direct visible page can override the generic scroll hook; canonical IDs unchanged",
          arguments: Decision.allCases)
    func exactVisiblePage(decision: Decision) async {
        let history = History(count: 300)
        let store = makeStore(history)
        store.loadFromDatabase(sessionId: "fixture", limit: ChatWindowLogic.initialTail)
        store.isPinnedToBottom = false
        let oldIDs = store.messages.map(\.id)
        var generic = 0, direct = 0
        var oldAtHook: [String] = []
        store.onWillPrependOlder = { generic += 1 }
        let callback: (@MainActor () -> Bool)?
        if decision == .absent { callback = nil }
        else {
            callback = {
                direct += 1
                oldAtHook = store.messages.map(\.id)
                return decision == .handled
            }
        }
        let added = await store.loadOlderFromDatabaseInBackground(sessionId: "fixture", pageSize: ChatWindowLogic.pageSize,
                                                                  beforeVisiblePrepend: callback)
        #expect(added)
        #expect(direct == (decision == .absent ? 0 : 1))
        #expect(generic == (decision == .handled ? 0 : 1))
        if decision != .absent { #expect(oldAtHook == oldIDs) }
        #expect(store.messages.map(\.id) == Array(history.rows.suffix(100)).map(\.id))
        #expect(Array(store.messages.suffix(60)).map(\.id) == oldIDs)
        #expect(store.messages.map(\.content) == Array(history.rows.suffix(100)).map(\.content))
        #expect(store.messages.map(\.reasoning) == Array(history.rows.suffix(100)).map(\.reasoning))
        #expect(store.messages.allSatisfy { $0.content.isEmpty && $0.parts.isEmpty })
        #expect(store.windowStart == 200 && !store.isPagingOlder)
    }

    @Test("Empty or nonvisible direct history applies the original policy without invoking the visible UI hook")
    func emptyAndNonvisible() async {
        let empty = History(count: 60), emptyStore = makeStore(empty)
        emptyStore.loadFromDatabase(sessionId: "fixture", limit: 60)
        var emptyCalls = 0
        emptyStore.onWillPrependOlder = { emptyCalls += 1 }
        let emptyAdded = await emptyStore.loadOlderFromDatabaseInBackground(sessionId: "fixture", pageSize: 40,
            beforeVisiblePrepend: { emptyCalls += 1; return true })
        #expect(!emptyAdded && emptyCalls == 0 && emptyStore.messages.count == 60)

        let history = History(count: 300), store = makeStore(history)
        store.loadFromDatabase(sessionId: "fixture", limit: 60)
        store.currentSessionID = "different"
        var calls = 0
        store.onWillPrependOlder = { calls += 1 }
        let added = await store.loadOlderFromDatabaseInBackground(sessionId: "fixture", pageSize: 40,
            beforeVisiblePrepend: { calls += 1; return true })
        #expect(added && calls == 0)
        #expect(store.feeds["fixture"]?.messages.map(\.id) == Array(history.rows.suffix(100)).map(\.id))
        #expect(store.currentSessionID == "different" && !store.isPagingOlder)
    }
}

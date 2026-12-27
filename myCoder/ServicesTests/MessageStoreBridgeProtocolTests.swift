import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие history-ветвей `MessageStore` через protocol-шов `MessageHistoryBridging`.
/// Дефолтная реализация в проде — `DatabaseBridge.shared`, здесь — детерминированный fake.
@MainActor
@Suite("MessageStore — history через protocol-bridge")
struct MessageStoreBridgeProtocolTests {

    /// `@unchecked`: тестовый двойник; поля задаёт тест до запуска стора,
    /// а стор обращается к мосту по одному вызову за раз (фоновая подгрузка
    /// идёт, пока главный актёр её ждёт) — одновременного доступа нет.
    private final class FakeBridge: MessageHistoryBridging, @unchecked Sendable {
        var tail: [Message] = []
        var totalCount = 0
        var older: ([Message], Bool) = ([], false)
        var newer: ([Message], Bool) = ([], false)
        var window: MessageWindow?
        var navigator: [UserMessageIndexEntry] = []
        var userCountBefore = 0
        var onUserCountBefore: (() -> Void)?
        private(set) var saved: [String] = []
        private(set) var deleted: [String] = []

        func loadMessageTail(sessionId: String, take: Int?) -> [Message] { tail }
        func messageCount(sessionId: String) -> Int { totalCount }
        func userMessageCountBefore(sessionId: String, index: Int) -> Int {
            onUserCountBefore?()
            return userCountBefore
        }
        func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] { navigator }
        func loadOlderPage(sessionId: String, beforeIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { older }
        func loadNewerPage(sessionId: String, afterIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { newer }
        func loadMessageWindow(sessionId: String, messageID: String, before: Int, after: Int) -> MessageWindow? { window }
        func saveMessage(_ message: Message, sessionId: String) { saved.append(message.id) }
        func deleteMessage(id: String) -> Bool {
            deleted.append(id)
            return true
        }
    }

    private func msg(_ id: String, streaming: Bool = false) -> Message {
        Message(id: id, role: .user, content: id, isStreaming: streaming, isFinished: true)
    }

    @Test("Экспорт доступен только для явно привязанного владельца ленты")
    func exportSnapshotRequiresTheExactInjectedOwner() {
        let a = DatabaseBridge(db: DatabaseManager(inMemory: true))
        let b = DatabaseBridge(db: DatabaseManager(inMemory: true))
        let storeA = MessageStore(bridge: a)
        let storeB = MessageStore(bridge: b)
        let unbound = MessageStore()
        let sameDatabaseButDifferentBridge = DatabaseBridge(db: a.db)

        var aFeed = MessageStore.SessionFeed()
        aFeed.messages = [Message(id: "same", role: .user, content: "ALPHA", isFinished: true)]
        var bFeed = MessageStore.SessionFeed()
        bFeed.messages = [Message(id: "same", role: .user, content: "BETA", isFinished: true)]
        for store in [storeA, storeB, unbound] { store.currentSessionID = "same-session" }
        storeA.feeds["same-session"] = aFeed
        storeB.feeds["same-session"] = bFeed
        unbound.feeds["same-session"] = bFeed

        #expect(storeA.exportSnapshot(ownedBy: a)?.map(\.content) == ["ALPHA"])
        #expect(storeB.exportSnapshot(ownedBy: b)?.map(\.content) == ["BETA"])
        #expect(storeA.exportSnapshot(ownedBy: b) == nil, "Retained StateObject under a changed AppState")
        #expect(storeB.exportSnapshot(ownedBy: a) == nil)
        #expect(unbound.exportSnapshot(ownedBy: a) == nil)
        #expect(storeA.exportSnapshot(ownedBy: sameDatabaseButDifferentBridge) == nil)
    }

    @Test("append в пустой фид: индекс первой строки 0 → старых сообщений нет")
    func appendSeedsWindowStartForNewChat() {
        let bridge = FakeBridge()
        bridge.totalCount = 0
        let store = MessageStore(bridge: bridge)
        store.currentSessionID = "new"
        store.append(msg("u1"), to: "new")
        #expect(store.windowStart == 0)
        #expect(!store.hasMoreMessages, "в новом чате нечего грузить выше первого сообщения")
    }

    @Test("append поверх сохранённой истории: индекс > 0 → старые есть")
    func appendAfterStoredHistoryKeepsPaging() {
        let bridge = FakeBridge()
        bridge.totalCount = 5
        let store = MessageStore(bridge: bridge)
        store.currentSessionID = "old"
        store.append(msg("u6"), to: "old")
        #expect(store.windowStart == 5)
        #expect(store.hasMoreMessages)
    }

    @Test("loadFromDatabase: пустой фид и refresh со стриминговой строкой")
    func loadFromDatabase() {
        let bridge = FakeBridge()
        bridge.tail = [msg("a"), msg("b")]
        bridge.totalCount = 2
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "s1")
        #expect(store.messages.map(\.id) == ["a", "b"])

        // Refresh: стриминговая строка в памяти не перезаписывается из БД.
        store.currentSessionID = "s1"
        bridge.tail = [msg("a", streaming: true), msg("b")]
        store.loadFromDatabase(sessionId: "s1")
        #expect(store.messages.first?.isStreaming == true)
    }

    @Test("loadOlderFromDatabase: новая страница и пустая → false")
    func loadOlder() {
        let bridge = FakeBridge()
        bridge.tail = [msg("b")]
        bridge.totalCount = 1
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "s1")

        bridge.older = ([msg("a")], true)
        #expect(store.loadOlderFromDatabase(sessionId: "s1"))
        #expect(store.messages.first?.id == "a")

        bridge.older = ([], false)
        #expect(!store.loadOlderFromDatabase(sessionId: "s1"))
    }

    enum CountReentryPath: CaseIterable, Sendable { case local, server }

    @Test("The final user-count read cannot publish a page after a same-chat round trip",
          arguments: CountReentryPath.allCases)
    func reentrantUserCountCannotCommitStalePage(path: CountReentryPath) throws {
        let session = "owner"
        let bridge = FakeBridge()
        bridge.tail = [msg("tail")]
        bridge.totalCount = 50
        bridge.older = ([msg("older")], true)
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: session)
        try #require(store.currentSessionID == session && store.windowStart != nil)
        let start = store.windowStart, oldCount = store.feeds[session]?.olderUserMessageCount
        let hasMore = store.hasMoreMessages, visit = store.partsHydrationVisitID
        var called = false
        bridge.onUserCountBefore = {
            called = true
            store.currentSessionID = "different"
            store.currentSessionID = session
        }
        @MainActor func load(_ allowed: @escaping @MainActor () -> Bool) -> Bool {
            switch path {
            case .local: return store.loadOlderFromDatabase(sessionId: session, mayApply: allowed)
            case .server: return store.mergeOlderMessages(converted: bridge.older.0, mayApply: allowed)
            }
        }
        #expect(!load { store.partsHydrationVisitID == visit })
        bridge.onUserCountBefore = nil
        #expect(called && store.currentSessionID == session)
        #expect(store.messages.map(\.id) == ["tail"])
        #expect(store.windowStart == start && store.hasMoreMessages == hasMore)
        #expect(store.feeds[session]?.olderUserMessageCount == oldCount)
        let current = store.partsHydrationVisitID
        #expect(load { store.partsHydrationVisitID == current })
        #expect(store.messages.map(\.id) == ["older", "tail"])
    }

    @Test("loadNewerFromDatabase: guard hasNewerMessages и новая страница")
    func loadNewer() {
        let bridge = FakeBridge()
        bridge.tail = [msg("a")]
        bridge.totalCount = 1
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "s1")
        #expect(!store.loadNewerFromDatabase(sessionId: "s1"))

        store.feeds["s1"]?.hasNewerMessages = true
        bridge.newer = ([msg("z")], false)
        #expect(store.loadNewerFromDatabase(sessionId: "s1"))
        #expect(store.messages.last?.id == "z")
    }

    @Test("jumpToMessage: guard/уже в фиде/нет окна/валидное окно")
    func jump() {
        let bridge = FakeBridge()
        bridge.tail = [msg("a")]
        bridge.totalCount = 1
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "s1")

        #expect(!store.jumpToMessage(sessionId: "other", messageID: "x"))
        #expect(store.jumpToMessage(sessionId: "s1", messageID: "a"))
        #expect(!store.jumpToMessage(sessionId: "s1", messageID: "missing"))

        bridge.window = MessageWindow(messages: [msg("m")], startIndex: 0, totalCount: 2)
        #expect(store.jumpToMessage(sessionId: "s1", messageID: "m"))
    }

    enum ReturnPath: CaseIterable, Sendable { case jump, older, newer, prepared }

    @Test("Navigation returns the live snapshot to one lane, not the abandoned disk copy",
          arguments: ReturnPath.allCases)
    func returningToDetachedStreamingRow(path: ReturnPath) throws {
        let session = "owner"
        let bridge = FakeBridge()
        bridge.tail = [msg("tail")]
        bridge.totalCount = 4
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: session)
        store.append(Message(id: "live", role: .assistant, content: "live partial",
                             isStreaming: true, isFinished: false), to: session)
        bridge.window = MessageWindow(messages: [msg("middle")], startIndex: 2, totalCount: 5)
        try #require(store.jumpToMessage(sessionId: session, messageID: "middle"))
        #expect(store.feeds[session]?.detachedStreaming.map(\.id) == ["live"])
        #expect(!store.messages.contains { $0.id == "live" })
        #expect(store.streamingSessionIDs == [session])
        store.update(id: "live") { $0.content += " + held chunk" }

        // A closed/reopened SQLite row does not carry the transient in-memory
        // isStreaming flag. Only the separate dead row should be repaired.
        let stale = Message(id: "live", role: .assistant, content: "Waiting for fixture to respond…",
                            isFinished: false)
        let dead = Message(id: "dead", role: .assistant, content: "Waiting for obsolete to respond…",
                           isFinished: false)
        let disk = [stale, dead]
        switch path {
        case .jump:
            bridge.window = MessageWindow(messages: disk, startIndex: 3, totalCount: 5)
            #expect(store.jumpToMessage(sessionId: session, messageID: "live"))
        case .older:
            bridge.older = (disk, false)
            #expect(store.loadOlderFromDatabase(sessionId: session, pageSize: 2))
        case .newer:
            bridge.newer = (disk, false)
            #expect(store.loadNewerFromDatabase(sessionId: session, pageSize: 2))
        case .prepared:
            var feed = try #require(store.feeds[session])
            let page = PreparedOlderPage(start: 2, fresh: InterruptedTurnRepairLogic.repaired(disk),
                                         hasMore: false, olderUserMessageCount: 0, renderedRows: [:])
            #expect(store.applyPreparedOlderPage(page, to: &feed, sessionId: session))
        }

        let live = try #require(store.messages.first { $0.id == "live" })
        #expect(live.content == "live partial + held chunk")
        #expect(live.isStreaming && !live.isFinished && !live.wasInterrupted)
        #expect(store.messages.first { $0.id == "dead" }?.wasInterrupted == true)
        #expect(store.feeds[session]?.detachedStreaming.isEmpty == true)
        #expect(store.streamingSessionIDs == [session])

        store.update(id: "live") {
            $0.content += " + final"
            $0.isFinished = true
            $0.setStreaming(false)
        }
        #expect(store.messages.filter { $0.id == "live" }.count == 1)
        #expect(store.messages.first { $0.id == "live" }?.content == "live partial + held chunk + final")
        #expect(store.streamingSessionIDs.isEmpty)
    }

    @Test("resetToTail не хоронит живой стрим DB-копией с отремонтированным хвостом")
    func resetToTailKeepsLiveStream() {
        let bridge = FakeBridge()
        bridge.tail = [msg("b")]
        bridge.totalCount = 1
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "s1")
        store.currentSessionID = "s1"
        store.append(
            Message(id: "live", role: .assistant, content: "стрим идёт",
                    isStreaming: true, isFinished: false),
            to: "s1"
        )

        bridge.tail = [
            msg("b"),
            Message(id: "live", role: .assistant, content: "Waiting for provider…",
                    isStreaming: false, isFinished: false),
        ]
        bridge.totalCount = 2
        store.resetToTail(sessionId: "s1")

        let live = store.messages.first { $0.id == "live" }
        #expect(live?.isStreaming == true)
        #expect(live?.isFinished == false)
        #expect(live?.content == "стрим идёт")
    }
}

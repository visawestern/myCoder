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
        private(set) var saved: [String] = []
        private(set) var deleted: [String] = []

        func loadMessageTail(sessionId: String, take: Int?) -> [Message] { tail }
        func messageCount(sessionId: String) -> Int { totalCount }
        func userMessageCountBefore(sessionId: String, index: Int) -> Int { userCountBefore }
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

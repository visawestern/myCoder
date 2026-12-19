import Foundation
import Testing
@testable import MyCoderServices
import MyCoderCore
import MyCoderStorage

@MainActor
@Suite("Сохранённый хвост виден до удалённой истории")
struct CachedOpeningHistoryTests {
    @Test("Добавляются только новые стабильные id после совпадающего суффикса")
    func matchingSuffixAllowsUnseenTail() {
        let original = ["x", "a", "b"]
        #expect(CachedOpeningHistorySync.overlappingPrefixCount(
            original: original, current: original, remote: ["a", "b", "c"]) == 2)
        #expect(CachedOpeningHistorySync.overlappingPrefixCount(
            original: original, current: original, remote: ["b", "c"]) == 1)
    }

    @Test("Отказ при отсутствии границы, дубликате или изменении локальной ленты")
    func rejectsUnsafeServerPages() {
        let original = ["x", "a", "b"]
        for remote in [[], ["a", "c"], ["b", "a", "c"], ["a", "b", "b", "c"],
                       ["b", "c", "c"], ["a", "b", ""], ["a", "b"], ["c", "a", "b", "z"]] {
            #expect(CachedOpeningHistorySync.overlappingPrefixCount(
                original: original, current: original, remote: remote) == nil)
        }
        #expect(CachedOpeningHistorySync.overlappingPrefixCount(
            original: [], current: [], remote: ["c"]) == nil)
        #expect(CachedOpeningHistorySync.overlappingPrefixCount(
            original: original, current: original + ["live-local"], remote: ["a", "b", "c"]) == nil)
        #expect(CachedOpeningHistorySync.overlappingPrefixCount(
            original: ["a", "b", "b"], current: ["a", "b", "b"], remote: ["b", "c"]) == nil)
    }

    @Test("Показ кеша не переписывает lite-части и не принимает снятый чат")
    func displayIsReadOnlyAndScoped() throws {
        let bridge = DatabaseBridge(db: DatabaseManager(inMemory: true))
        let session = UUID().uuidString
        try bridge.db.insertProject(id: "/tmp/fixture-local-history", name: "Fixture", path: "/tmp/fixture-local-history")
        try bridge.db.insertSession(id: session, projectId: "/tmp/fixture-local-history", title: "Chat", directory: "/tmp/fixture-local-history")
        try bridge.db.insertMessage(id: "one", sessionId: session, role: "assistant", content: "saved partial", isFinished: false)
        try bridge.db.insertMessagePart(id: "tool", messageId: "one", type: "tool_call", toolName: "read_file",
                                        toolArgs: #"{"path":"a.txt"}"#, toolResult: "real result content",
                                        toolCallId: "call-id", sequenceOrder: 0)
        let snapshot = try #require(CachedOpeningHistory.read(for: session, bridge: bridge))
        let store = MessageStore(bridge: bridge)
        store.currentSessionID = "neighbor"
        #expect(!store.displayCachedOpeningHistory(snapshot, sessionID: session))
        #expect(store.messages.isEmpty)

        store.currentSessionID = session
        #expect(store.displayCachedOpeningHistory(snapshot, sessionID: session))
        #expect(store.messages.map(\.id) == ["one"])
        #expect(!store.messages[0].isFinished)
        let parts = try bridge.db.getMessageParts(messageId: "one")
        #expect(parts.count == 1)
        #expect(parts.first?.toolArgs == #"{"path":"a.txt"}"#)
        #expect(parts.first?.toolResult == "real result content")

        store.append(Message(id: "concurrent-local", role: .user, content: "new local message"), to: session)
        #expect(!store.displayCachedOpeningHistory(snapshot, sessionID: session))
        #expect(store.messages.map(\.id) == ["one", "concurrent-local"])
    }

    @Test("Последние 60, навигатор, и короткие 11 совпадают с прежней загрузкой")
    func localVisibleIDsAndPagingMatch() throws {
        let bridge = DatabaseBridge(db: DatabaseManager(inMemory: true))
        let project = "/tmp/fixture-cached-ids"
        try bridge.db.insertProject(id: project, name: "Fixture", path: project)
        for count in [11, 71] {
            let session = "ses-fixture-\(count)"
            try bridge.db.insertSession(id: session, projectId: project, title: "Chat", directory: project)
            for row in 0 ..< count {
                try bridge.db.insertMessage(id: "\(session)-\(row)", sessionId: session,
                                            role: row.isMultiple(of: 2) ? "user" : "assistant",
                                            content: "Message \(row)", isFinished: true)
            }
            let baseline = MessageStore(bridge: bridge)
            baseline.loadFromDatabase(sessionId: session, limit: ChatWindowLogic.initialTail)
            let cached = MessageStore(bridge: bridge)
            cached.currentSessionID = session
            let snapshot = try #require(CachedOpeningHistory.read(for: session, bridge: bridge))
            #expect(cached.displayCachedOpeningHistory(snapshot, sessionID: session))
            #expect(cached.messages.map(\.id) == baseline.messages.map(\.id))
            #expect(cached.messages.map(\.content) == baseline.messages.map(\.content))
            #expect(cached.messages.count == min(count, 60))
            #expect(cached.windowStart == max(0, count - 60))
            #expect(cached.windowStart == baseline.windowStart)
            #expect(cached.hasMoreMessages == baseline.hasMoreMessages)
            #expect(cached.olderUserMessageCount == baseline.olderUserMessageCount)
            #expect(cached.navigatorIndex == baseline.navigatorIndex)
        }
    }

    @Test("Отмена убирает только владельца прежнего запроса до нового открытия")
    func cancellingDropsOwnership() {
        let store = MessageStore(bridge: DatabaseBridge(db: DatabaseManager(inMemory: true)))
        let worker = Task { _ = try? await Task.sleep(for: .seconds(10)) }
        store.openingHistoryID = UUID()
        store.loadingSessionID = "former"
        store.openingHistory = worker
        store.cancelOpeningHistory()
        #expect(worker.isCancelled)
        #expect(store.openingHistoryID == nil)
        #expect(store.loadingSessionID == nil)
    }
}

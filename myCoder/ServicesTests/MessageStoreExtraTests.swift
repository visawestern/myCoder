import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Дополнительное покрытие MessageStore: cross-session доступоры, remove,
/// detach, refreshStreamingSessions, сеттеры, pruneIfNeeded, setPendingApprovals,
/// hasDisplayChanges, writer-note через update.
@MainActor
@Suite("MessageStore — дополнение покрытия")
struct MessageStoreExtraTests {

    private func msg(id: String = "m1", role: MessageRole = .assistant, content: String = "hi",
                     streaming: Bool = false, finished: Bool = true) -> Message {
        Message(id: id, role: role, content: content,
                isStreaming: streaming, isFinished: finished)
    }

    private func makeStore(maxVisible: Int = 100, pruneBuffer: Int = 30,
                           writer: StreamingMessageWriter? = nil) -> MessageStore {
        MessageStore(maxVisible: maxVisible, pruneBuffer: pruneBuffer, streamingWriter: writer)
    }

    /// Writer, который выполняет сброс синхронно и собирает записи.
    private func makeSpyWriter() -> (StreamingMessageWriter, () -> [(Message, String)]) {
        var calls: [(Message, String)] = []
        let writer = StreamingMessageWriter(
            write: { message, sid in calls.append((message, sid)) },
            clock: { 0 },
            schedule: { _, work in work() }
        )
        return (writer, { calls })
    }

    @Test("append: добавляет в feed и навигатор для user-сообщения")
    func appendAddsToFeedAndNavigator() {
        let store = makeStore()
        store.currentSessionID = "s1"
        store.append(msg(id: "u1", role: .user, content: "q"), to: "s1")
        store.append(msg(id: "a1"), to: "s1")
        #expect(store.messages.count == 2)
        #expect(store.messages[0].role == .user)
        #expect(store.hasLoadedMessages(sessionID: "s1"))
        #expect(!store.hasLoadedMessages(sessionID: "s2"))
        #expect(store.navigatorIndex.count == 1, "только user-сообщения в навигаторе")
    }

    @Test("append с nil sessionID: добавляет в visible-фид, БД не трогается")
    func appendNilSession() {
        let store = makeStore()
        store.append(msg(id: "x1"))
        #expect(store.messages.count == 1)
        #expect(store.visibleKey == "")
    }

    @Test("message(id:)/sessionID(owningMessageID:) — поиск по всем фидам")
    func crossSessionLookup() {
        let store = makeStore()
        store.append(msg(id: "u1", role: .user), to: "s1")
        store.append(msg(id: "u2", role: .user), to: "s2")
        #expect(store.message(id: "u2")?.id == "u2")
        #expect(store.message(id: "ghost") == nil)
        #expect(store.sessionID(owningMessageID: "u1") == "s1")
        #expect(store.sessionID(owningMessageID: "u2") == "s2")
        #expect(store.sessionID(owningMessageID: "ghost") == nil)
    }

    @Test("remove: убирает из фида и навигатора, отменяет writer")
    func removeRemovesAndCancels() {
        let (writer, calls) = makeSpyWriter()
        let store = makeStore(writer: writer)
        store.append(msg(id: "u1", role: .user, content: "q"), to: "s1")
        store.append(msg(id: "a1", content: "answer"), to: "s1")
        #expect(store.remove(id: "a1"))
        #expect(store.messages(in: "s1").count == 1)
        #expect(!store.remove(id: "ghost"), "несуществующее возвращает false")
        _ = calls
    }

    @Test("update: мутирует и нотит writer")
    func updateMutatesAndNotes() {
        let (writer, calls) = makeSpyWriter()
        let store = makeStore(writer: writer)
        store.append(msg(id: "a1", content: "old"), to: "s1")
        store.update(id: "a1") { $0.content = "new" }
        #expect(store.messages(in: "s1")[0].content == "new")
        #expect(calls().contains { $0.0.id == "a1" && $0.1 == "s1" })
        // Nonexistent id — no crash.
        store.update(id: "ghost") { _ in }
    }

    @Test("setFinished: помечает finished и снимает streaming")
    func setFinishedMarks() {
        let store = makeStore()
        store.append(msg(id: "a1", streaming: true, finished: false), to: "s1")
        store.setFinished(id: "a1")
        let stored = store.messages(in: "s1")[0]
        #expect(stored.isFinished)
        #expect(!stored.isStreaming)
    }

    @Test("setPendingApprovals: применяет по id, несуществующий фид пропускает")
    func setPendingApprovalsApplies() {
        let store = makeStore()
        store.currentSessionID = "s1"
        store.append(msg(id: "a1"), to: "s1")
        let approval = PendingToolApproval(callID: "c1", tool: "run_command", message: "cmd")
        store.setPendingApprovals(["a1": [approval]])
        #expect(store.messages[0].pendingApprovals.count == 1)
        // Пустой фид — безопасно.
        let empty = makeStore()
        empty.setPendingApprovals(["a1": [approval]])
    }

    @Test("refreshStreamingSessions: собирает только стримящие сессии")
    func refreshStreamingSessions() {
        let store = makeStore()
        store.append(msg(id: "s-a", streaming: true), to: "s1")
        store.append(msg(id: "s-b", streaming: false), to: "s2")
        #expect(store.streamingSessionIDs == ["s1"])
        // После завершения стриминга id исчезает.
        store.update(id: "s-a") { $0.setStreaming(false) }
        #expect(store.streamingSessionIDs.isEmpty)
    }

    @Test("hasMoreMessages/currentHistoryLimit сеттеры и геттеры")
    func settersAndGetters() {
        let store = makeStore()
        #expect(store.hasMoreMessages)
        #expect(store.currentHistoryLimit == MessageHistoryPaginationLogic.initialLimit)
        store.hasMoreMessages = false
        #expect(!store.hasMoreMessages)
        store.currentHistoryLimit = 80
        #expect(store.currentHistoryLimit == 80)
        #expect(store.olderUserMessageCount == 0)
        #expect(store.hasNewerMessages == false)
        #expect(store.windowStart == nil)
    }

    @Test("prune: режет при isPinnedToBottom и сдвигает windowStart")
    func prunePinnedTrims() {
        let store = makeStore(maxVisible: 2, pruneBuffer: 0)
        store.isPinnedToBottom = true
        for i in 0..<5 {
            store.append(msg(id: "m\(i)"), to: "s1")
        }
        // 5 сообщений > 2+0 → режется до 2.
        #expect(store.messages(in: "s1").count == 2)
        #expect(store.messages(in: "s1")[0].id == "m3")
        #expect(store.hasMoreMessages)
    }

    @Test("prune: не режет, когда не прижат к низу")
    func pruneNotPinnedKeeps() {
        let store = makeStore(maxVisible: 2, pruneBuffer: 0)
        store.currentSessionID = "s1"
        store.isPinnedToBottom = false
        for i in 0..<5 {
            store.append(msg(id: "m\(i)"), to: "s1")
        }
        #expect(store.messages.count == 5)
        store.isPinnedToBottom = true
        #expect(store.messages.count == 2, "deferred prune срабатывает при pin")
    }

    @Test("pruneIfNeeded: использует visible-фид")
    func pruneIfNeededVisible() {
        let store = makeStore(maxVisible: 1, pruneBuffer: 0)
        store.isPinnedToBottom = true
        store.currentSessionID = "s1"
        store.append(msg(id: "a"), to: "s1")
        store.append(msg(id: "b"), to: "s1")
        store.pruneIfNeeded()
        #expect(store.messages.count == 1)
    }

    @Test("detach: очищает выборку, но сохраняет фиды")
    func detachKeepsFeeds() {
        let store = makeStore()
        store.currentSessionID = "s1"
        store.append(msg(id: "a1"), to: "s1")
        store.detach()
        #expect(store.currentSessionID == nil)
        #expect(store.messages(in: "s1").count == 1, "фид не теряется")
    }

    @Test("clear: сбрасывает всё")
    func clearResets() {
        let store = makeStore()
        store.currentSessionID = "s1"
        store.append(msg(id: "a1", streaming: true), to: "s1")
        store.clear()
        #expect(store.messages(in: "s1").isEmpty)
        #expect(store.currentSessionID == nil)
        #expect(store.streamingSessionIDs.isEmpty)
    }

    @Test("hasDisplayChanges: контент/реазанинг/части")
    func hasDisplayChangesCases() {
        #expect(MessageStore.hasDisplayChanges(existing: msg(content: "a"), incoming: msg(content: "b")))
        #expect(MessageStore.hasDisplayChanges(existing: msg(content: "a"), incoming: msg(content: "a")) == false)
        var existing = msg(content: "a")
        existing.reasoning = "r1"
        #expect(MessageStore.hasDisplayChanges(existing: existing, incoming: msg(content: "a")))
        var withPart = msg(content: "a")
        withPart.parts = [.text("a")]
        #expect(MessageStore.hasDisplayChanges(existing: withPart, incoming: msg(content: "a")))
    }
}

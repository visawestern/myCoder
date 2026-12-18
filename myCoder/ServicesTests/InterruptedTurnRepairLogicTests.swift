import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ремонт оборванных ходов: ассистентское сообщение, сохранённое в БД как
/// незавершённое и не стримящееся в памяти, означает «приложение умерло
/// посреди хода». Оно не должно вечно выглядеть живым «Waiting for …».
@Suite("InterruptedTurnRepairLogic: мёртвые ходы не выглядят живыми")
struct InterruptedTurnRepairLogicTests {

    private let waiting = "Waiting for NVIDIA 2 (stepfun-ai/step-5-preview) to respond…"

    private func deadWaiting() -> Message {
        Message(
            id: "dead1", role: .assistant, content: waiting,
            isStreaming: false,
            parts: [.text(waiting)],
            isFinished: false
        )
    }

    @Test("Зависший Waiting-only ход закрывается и честно помечается прерванным")
    func waitingOnlyTurnIsClosedWithHonestNote() {
        let repaired = InterruptedTurnRepairLogic.repaired([deadWaiting()])
        let message = repaired[0]
        #expect(message.isFinished)
        #expect(message.content == InterruptedTurnRepairLogic.interruptedNote)
        #expect(!message.content.contains("Waiting for "))
        for part in message.parts {
            if case .text(let text) = part {
                #expect(!text.contains("Waiting for "), "текстовая часть тоже не должна врать, что ждём провайдера")
            }
        }
    }

    @Test("Незавершённый ход с реальным частичным ответом только закрывается")
    func partialAnswerIsFinishedButKept() {
        let original = Message(
            id: "partial", role: .assistant,
            content: "Нашёл три контракта: web.rs, web_pages.rs…",
            isStreaming: false,
            parts: [
                .text("Нашёл три контракта: web.rs, web_pages.rs…"),
                .toolCall(name: "read", args: "{}", result: nil, callID: "c1"),
            ],
            isFinished: false
        )
        let repaired = InterruptedTurnRepairLogic.repaired([original])[0]
        #expect(repaired.isFinished)
        #expect(repaired.content == original.content)
        #expect(repaired.parts.count == original.parts.count)
    }

    @Test("Живой стримящий ход не трогаем")
    func streamingTurnIsUntouched() {
        let live = Message(
            id: "live", role: .assistant, content: waiting,
            isStreaming: true,
            parts: [.text(waiting)],
            isFinished: false
        )
        let repaired = InterruptedTurnRepairLogic.repaired([live])[0]
        #expect(!repaired.isFinished)
        #expect(repaired.content == waiting)
    }

    @Test("Уже завершённое сообщение не трогаем, даже если там статусная строка")
    func finishedTurnIsUntouched() {
        let done = Message(
            id: "done", role: .assistant, content: waiting,
            isStreaming: false, isFinished: true
        )
        let repaired = InterruptedTurnRepairLogic.repaired([done])[0]
        #expect(repaired.content == waiting)
        #expect(repaired.parts.isEmpty)
    }

    @Test("Пользовательские сообщения не трогаем")
    func userMessagesAreUntouched() {
        let user = Message(
            id: "u1", role: .user, content: waiting,
            isStreaming: false, isFinished: false
        )
        let repaired = InterruptedTurnRepairLogic.repaired([user])[0]
        #expect(!repaired.isFinished)
        #expect(repaired.content == waiting)
    }

    @Test("Пустой мёртвый ход получает честную пометку вместо пустого пузыря")
    func emptyDeadTurnGetsNote() {
        let empty = Message(
            id: "empty", role: .assistant, content: "",
            isStreaming: false, isFinished: false
        )
        let repaired = InterruptedTurnRepairLogic.repaired([empty])[0]
        #expect(repaired.isFinished)
        #expect(repaired.content == InterruptedTurnRepairLogic.interruptedNote)
        #expect(repaired.parts.count == 1)
    }

    @Test("Ход только с рассуждением закрывается, рассуждение сохраняется")
    func reasoningOnlyTurnIsKept() {
        let thinking = Message(
            id: "think", role: .assistant, content: "",
            isStreaming: false,
            parts: [.reasoning("надо проверить контракты")],
            reasoning: "надо проверить контракты",
            isFinished: false
        )
        let repaired = InterruptedTurnRepairLogic.repaired([thinking])[0]
        #expect(repaired.isFinished)
        #expect(repaired.content.isEmpty)
        #expect(repaired.reasoning == "надо проверить контракты")
    }

    @Test("changedIDs возвращает ровно те сообщения, которые изменились")
    func changedIDs() {
        let messages = [
            deadWaiting(),
            Message(id: "ok", role: .assistant, content: "готово", isFinished: true),
            Message(id: "u", role: .user, content: "вопрос", isFinished: false),
        ]
        let changed = InterruptedTurnRepairLogic.changedIDs(in: messages)
        #expect(changed == ["dead1"])
    }
}

/// Интеграция со стором: загрузка хвоста ремонтирует мёртвые ходы и пишет
/// ремонт обратно в БД, но никогда не хоронит живой стримящий ход.
@MainActor
@Suite("MessageStore: ремонт оборванных ходов при загрузке истории")
struct InterruptedTurnStoreTests {

    /// `@unchecked`: тестовый двойник; поля задаёт тест до запуска стора,
    /// а стор обращается к мосту по одному вызову за раз (фоновая подгрузка
    /// идёт, пока главный актёр её ждёт) — одновременного доступа нет.
    private final class RepairFakeBridge: MessageHistoryBridging, @unchecked Sendable {
        var tail: [Message] = []
        var totalCount = 0
        var savedMessages: [(message: Message, sessionId: String)] = []

        func loadMessageTail(sessionId: String, take: Int?) -> [Message] { tail }
        func messageCount(sessionId: String) -> Int { totalCount }
        func userMessageCountBefore(sessionId: String, index: Int) -> Int { 0 }
        func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] { [] }
        func loadOlderPage(sessionId: String, beforeIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { ([], false) }
        func loadNewerPage(sessionId: String, afterIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { ([], false) }
        func loadMessageWindow(sessionId: String, messageID: String, before: Int, after: Int) -> MessageWindow? { nil }
        func saveMessage(_ message: Message, sessionId: String) { savedMessages.append((message, sessionId)) }
        func deleteMessage(id: String) {}
    }

    @Test("loadFromDatabase ремонтирует и сохраняет мёртвый ход")
    func tailLoadRepairsAndPersistsDeadTurn() {
        let bridge = RepairFakeBridge()
        let waiting = "Waiting for NVIDIA 2 (stepfun-ai/step-5-preview) to respond…"
        bridge.tail = [
            Message(id: "u1", role: .user, content: "цель", isFinished: true),
            Message(id: "dead1", role: .assistant, content: waiting,
                    isStreaming: false, parts: [.text(waiting)], isFinished: false),
        ]
        bridge.totalCount = 2

        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "s1")

        let dead = store.messages.first { $0.id == "dead1" }
        #expect(dead?.isFinished == true)
        #expect(dead?.content == InterruptedTurnRepairLogic.interruptedNote)

        let persisted = bridge.savedMessages.filter { $0.message.id == "dead1" }
        #expect(persisted.count == 1)
        #expect(persisted.first?.message.isFinished == true)
        #expect(persisted.first?.sessionId == "s1")
    }

    @Test("loadFromDatabase не хоронит живой стримящий ход и не пишет его ремонт в БД")
    func tailLoadDoesNotBuryLiveStream() {
        let bridge = RepairFakeBridge()
        let waiting = "Waiting for NVIDIA 2 (stepfun-ai/step-5-preview) to respond…"

        let store = MessageStore(bridge: bridge)
        store.currentSessionID = "s1"
        store.append(
            Message(id: "live1", role: .assistant, content: waiting,
                    isStreaming: true, parts: [.text(waiting)], isFinished: false),
            to: "s1"
        )
        bridge.savedMessages.removeAll()

        // БД- копия того же хода: незавершённая, не стримящаяся (проекция загрузки).
        bridge.tail = [
            Message(id: "live1", role: .assistant, content: waiting,
                    isStreaming: false, parts: [.text(waiting)], isFinished: false),
        ]
        bridge.totalCount = 1
        store.loadFromDatabase(sessionId: "s1")

        let live = store.messages.first { $0.id == "live1" }
        #expect(live?.isStreaming == true)
        #expect(live?.isFinished == false)
        #expect(live?.content == waiting)
        // Ни одной записи «завершено» для живого id (флаш стрима — незавершённый).
        #expect(bridge.savedMessages.filter { $0.message.id == "live1" }.allSatisfy { !$0.message.isFinished })
    }
}

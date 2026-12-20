import Foundation
import SQLite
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
        #expect(repaired.isFinished && repaired.wasInterrupted)
        #expect(repaired.content == original.content)
        #expect(repaired.parts.count == original.parts.count)
    }

    @Test("Оборванная проза с маркерами и многострочный ответ сохраняются полностью", arguments: [
        "Первый шаг готов. Waiting for restart в выводе сервиса.",
        "Запись: ⏳ Running tools… это часть журнала, не статус чата.",
        "Waiting for worker to respond… так выглядит первая запись журнала.",
        "Waiting for worker to respond…\nВторая строка содержит результат.",
        "Thinking… (worker) — пример из документации."
    ])
    func markerInPartialAnswerIsPreserved(_ answer: String) {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_070)
        let original = Message(id: "partial-status", role: .assistant, content: answer,
                               parts: [.text(answer)], isFinished: false, timestamp: timestamp)
        let repaired = InterruptedTurnRepairLogic.repaired(original)
        #expect(repaired.isFinished)
        #expect(repaired.id == original.id)
        #expect(repaired.timestamp == timestamp)
        #expect(repaired.content == answer)
        #expect(repaired.parts.map(\.id) == original.parts.map(\.id))
        #expect(!InterruptedTurnRepairLogic.isStatusOnly(answer))
    }

    @Test("Реальная структурированная часть не теряется за сохранённым статусом")
    func structuredTextWithStatusMarkerIsPreserved() {
        let answer = "Результат: Waiting for restart и ⏳ из лога сервиса."
        let original = Message(id: "partial-parts", role: .assistant, content: waiting,
                               parts: [.reasoning("fixture thought"), .text(answer)],
                               reasoning: "fixture thought", isFinished: false)
        let actual = InterruptedTurnRepairLogic.repaired(original)
        #expect(actual.isFinished)
        #expect(actual.content == answer)
        #expect(actual.reasoning == original.reasoning)
        #expect(actual.parts.map(\.id) == original.parts.map(\.id))
    }

    @Test("Настоящие, сгенерированные приложением статусы по-прежнему получают пометку")
    func generatedWaitingAndThinkingAreReplaced() {
        let statuses = [
            SendStatusText.waitingForResponse(modelID: "fixture-model", providerName: "Fixture Provider"),
            SendStatusText.waitingForResponse(modelID: "", providerName: "Fixture Provider"),
            SendStatusText.waitingForResponse(modelID: "fixture-model", providerName: nil),
            SendStatusText.waitingForResponse(modelID: "", providerName: nil),
            SendStatusText.thinkingPlaceholder(modelID: "fixture-model (nested)"),
            SendStatusText.thinkingPlaceholder(modelID: "")
        ]
        for status in statuses {
            let original = Message(id: "local-status", role: .assistant, content: status,
                                   parts: [.text(status)], isFinished: false)
            let actual = InterruptedTurnRepairLogic.repaired(original)
            #expect(actual.isFinished)
            #expect(actual.content == InterruptedTurnRepairLogic.interruptedNote)
            let expected: [MessagePartContent] = [.text(InterruptedTurnRepairLogic.interruptedNote)]
            #expect(actual.parts.map(\.id) == expected.map(\.id))
        }
    }

    @Test("Ответ, дословно содержащий пометку о прерывании, не дублируется")
    func literalNoteInProviderTextDoesNotCreateAnExtraPart() throws {
        let literal = InterruptedTurnRepairLogic.interruptedNote
        let original = Message(id: "literal", role: .assistant, content: waiting,
                               parts: [.reasoning("fixture thought"), .text(literal)], isFinished: false)
        let repaired = InterruptedTurnRepairLogic.repaired(original)
        let plan = try #require(InterruptedTurnRepairLogic.storageRepair(from: original, to: repaired))
        #expect(repaired.content == literal)
        guard case .unchanged = plan.textEdit else {
            Issue.record("body projection must not introduce an extra status part")
            return
        }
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
        #expect(!repaired.isFinished && !repaired.wasInterrupted)
        #expect(repaired.content == waiting)
    }

    @Test("Уже завершённое сообщение не трогаем, даже если там статусная строка")
    func finishedTurnIsUntouched() {
        let done = Message(
            id: "done", role: .assistant, content: waiting,
            isStreaming: false, isFinished: true
        )
        let repaired = InterruptedTurnRepairLogic.repaired([done])[0]
        #expect(!repaired.wasInterrupted && repaired.content == waiting)
        #expect(repaired.parts.isEmpty)
    }

    @Test("Пользовательские сообщения не трогаем")
    func userMessagesAreUntouched() {
        let user = Message(
            id: "u1", role: .user, content: waiting,
            isStreaming: false, isFinished: false
        )
        let repaired = InterruptedTurnRepairLogic.repaired([user])[0]
        #expect(!repaired.isFinished && !repaired.wasInterrupted)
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
    private final class RepairFakeBridge: InterruptedTurnRepairPersisting, @unchecked Sendable {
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
        func persistInterruptedTurnRepair(_ repair: InterruptedTurnStorageRepair, sessionId: String) -> Bool {
            let message = InterruptedTurnRepairLogic.repaired(repair.original)
            savedMessages.append((message, sessionId))
            return true
        }
        func deleteMessage(id: String) -> Bool { true }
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
        #expect(live?.isFinished == false && live?.wasInterrupted == false)
        #expect(live?.content == waiting)
        // Ни одной записи «завершено» для живого id (флаш стрима — незавершённый).
        #expect(bridge.savedMessages.filter { $0.message.id == "live1" }.allSatisfy { !$0.message.isFinished })
    }
}

@MainActor
@Suite("Interrupted turn recovery through a reopened SQLite file")
struct InterruptedTurnSQLiteTests {
    @Test(arguments: [false, true])
    func preservesProviderContentAndDoesNotRewriteOnSecondOpen(resetTail: Bool) throws {
        let file = try newFixtureFile()
        let directory = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }

        let waiting = SendStatusText.waitingForResponse(modelID: "fixture-model", providerName: "Fixture Provider")
        let thinking = SendStatusText.thinkingPlaceholder(modelID: "fixture (nested)")
        let partial = "Начало: Waiting for worker in the migration notes. 🧪"
        let multiline = "Waiting for worker to respond…\nВторая строка содержит результат 中."
        let fromParts = "Данные: Waiting for restart и ⏳ из вывода."
        let explicitStop = "После явной остановки сохраняем частичный ответ — résumé."
        let sessionID = "fixture-interrupted-file"
        let richParts: [MessagePartContent] = [
            .reasoning("reasoning fixture: ё and 🙂"),
            .compiledContext("context fixture: café and 中"),
            .image(base64: "Zml4dHVyZS1ieXRlcw==", mimeType: "image/png"),
            .toolCall(name: "read_file", args: "{\"path\":\"fixture-only\"}",
                      result: "tool output fixture: 🧪", callID: "fixture-tool"),
        ]
        let records = [
            Message(id: "body", role: .assistant, content: partial,
                    isStreaming: true, parts: [.text(partial)], isFinished: false),
            Message(id: "multiline", role: .assistant, content: multiline,
                    isStreaming: true, parts: [.text(multiline)], isFinished: false),
            Message(id: "structured", role: .assistant, content: waiting,
                    isStreaming: true, parts: richParts + [.text(fromParts)], isFinished: false),
            Message(id: "wait", role: .assistant, content: waiting,
                    isStreaming: true, parts: [.text(waiting)], isFinished: false),
            Message(id: "think", role: .assistant, content: thinking,
                    isStreaming: true, parts: [.text(thinking)], isFinished: false),
            stoppedMessage(text: explicitStop, waiting: waiting),
            Message(id: "done", role: .assistant, content: "Done", parts: [.text("Done")], isFinished: true),
        ]
        let note = InterruptedTurnRepairLogic.interruptedNote
        let expected = ["body": partial, "multiline": multiline, "structured": fromParts,
                        "wait": note, "think": note, "stop": explicitStop, "done": "Done"]

        var originalRich: [StoredPartProbe] = []
        var originalMetadata: [String] = []
        let rawMetadata = #" { "unrelated": ["café", true] } "#
        var repairedMetadata: String?
        do {
            let (database, connection) = try openFixture(at: file)
            defer { database.db = nil }
            let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
            for record in records { bridge.saveMessage(record, sessionId: sessionID) }
            let before = bridge.loadMessageTailFull(sessionId: sessionID, take: nil)
            try #require(before.count == records.count)
            #expect(Set(InterruptedTurnRepairLogic.changedIDs(in: before))
                    == Set(["body", "multiline", "structured", "wait", "think"]))
            #expect(before.first { $0.id == "structured" }?.content == waiting)
            #expect(before.first { $0.id == "stop" }?.content == explicitStop)
            try connection.run("""
                UPDATE messages SET reasoning = ?, metadata = ?, model_id = ?, provider_id = ?,
                  prompt_tokens = ?, completion_tokens = ?, cost_usd = ?, created_at = ?
                WHERE id = ?
                """, "stored reasoning metadata", rawMetadata, "fixture-model", "fixture-provider",
                Int64(11), Int64(13), 0.125, Int64(1_700_000_001), "structured")
            originalRich = try storedParts(on: connection, messageID: "structured")
            originalMetadata = try metadata(on: connection, messageID: "structured")
            #expect(originalRich.count == 5)
            #expect(originalRich.contains { $0.type == "reasoning" && $0.content == "reasoning fixture: ё and 🙂" })
            #expect(originalRich.contains { $0.type == "tool_call" && $0.result == "tool output fixture: 🧪" })
            #expect(!originalMetadata.isEmpty)
            #expect(connection.totalChanges > 0)
        }

        do {
            let (database, connection) = try openFixture(at: file)
            defer { database.db = nil }
            let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
            let firstOpen = MessageStore(bridge: bridge)
            let writesBefore = connection.totalChanges
            if resetTail {
                firstOpen.currentSessionID = sessionID
                firstOpen.resetToTail(sessionId: sessionID)
            } else {
                firstOpen.loadFromDatabase(sessionId: sessionID)
            }
            try expectFinished(firstOpen.messages, expected: expected)
            try expectFinished(bridge.loadMessageTailFull(sessionId: sessionID, take: nil), expected: expected)
            #expect(try storedParts(on: connection, messageID: "structured") == originalRich)
            #expect(try metadata(on: connection, messageID: "structured") == originalMetadata)
            let stored = try connection.scalar("SELECT metadata FROM messages WHERE id = 'structured'") as? String
            let json = try #require(stored)
            let fields = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            #expect((fields?["metadataBeforeInterruption"] as? String)?.utf8.elementsEqual(rawMetadata.utf8) == true)
            repairedMetadata = json
            #expect(connection.totalChanges > writesBefore)
        }

        do {
            let (database, connection) = try openFixture(at: file)
            defer { database.db = nil }
            let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
            let secondOpen = MessageStore(bridge: bridge)
            let writesBefore = connection.totalChanges
            if resetTail {
                secondOpen.currentSessionID = sessionID
                secondOpen.resetToTail(sessionId: sessionID)
            } else {
                secondOpen.loadFromDatabase(sessionId: sessionID)
            }
            try expectFinished(secondOpen.messages, expected: expected)
            #expect(try storedParts(on: connection, messageID: "structured") == originalRich)
            #expect(try metadata(on: connection, messageID: "structured") == originalMetadata)
            #expect(try connection.scalar("SELECT metadata FROM messages WHERE id = 'structured'") as? String == repairedMetadata)
            #expect(connection.totalChanges == writesBefore, "reopening repaired rows must not write again")
        }
    }

    enum RejectCase: CaseIterable, Equatable, Sendable {
        case wrongSession, bodyChanged, textPartChanged, partLayoutChanged, completed, roleChanged
    }

    @Test(arguments: RejectCase.allCases)
    func refusesStaleOrWrongHistoryRows(_ scenario: RejectCase) throws {
        let file = try newFixtureFile()
        let directory = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (database, connection) = try openFixture(at: file)
        defer { database.db = nil }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
        let waiting = SendStatusText.waitingForResponse(modelID: "fixture", providerName: nil)
        bridge.saveMessage(Message(id: "compare", role: .assistant, content: waiting,
                                   parts: [.text(waiting)], isFinished: false), sessionId: "owned")
        let source = try #require(bridge.loadMessageTail(sessionId: "owned", take: nil).first)
        let plan = try #require(InterruptedTurnRepairLogic.storageRepair(
            from: source, to: InterruptedTurnRepairLogic.repaired(source)))
        switch scenario {
        case .wrongSession: break
        case .bodyChanged:
            try connection.run("UPDATE messages SET content = 'new body' WHERE id = 'compare'")
        case .textPartChanged:
            try connection.run("UPDATE message_parts SET content = 'new text' WHERE message_id = 'compare'")
        case .partLayoutChanged:
            try connection.run("UPDATE message_parts SET type = 'reasoning' WHERE message_id = 'compare'")
        case .completed:
            try connection.run("UPDATE messages SET is_finished = 1 WHERE id = 'compare'")
        case .roleChanged:
            try connection.run("UPDATE messages SET role = 'user' WHERE id = 'compare'")
        }
        let writesBefore = connection.totalChanges
        let snapshot = try storedParts(on: connection, messageID: "compare")
        #expect(!bridge.persistInterruptedTurnRepair(plan, sessionId: scenario == .wrongSession ? "other" : "owned"))
        #expect(connection.totalChanges == writesBefore)
        #expect(try storedParts(on: connection, messageID: "compare") == snapshot)
    }

    @Test(arguments: [false, true])
    func editsOnlyActualStatusTextAndKeepsOtherRowIDs(replacing: Bool) throws {
        let file = try newFixtureFile()
        let directory = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (database, connection) = try openFixture(at: file)
        defer { database.db = nil }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
        let waiting = SendStatusText.waitingForResponse(modelID: "exact fixture", providerName: nil)
        let payload: MessagePartContent = .reasoning("original hidden bytes 🧪")
        let parts: [MessagePartContent] = replacing
            ? [.stepStart, .text(waiting), payload, .text(waiting), .stepFinish]
            : [payload, .stepFinish]
        bridge.saveMessage(Message(id: "text-edit", role: .assistant, content: waiting,
                                   parts: parts, isFinished: false), sessionId: "owned")
        let original = try storedParts(on: connection, messageID: "text-edit")
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "owned")
        let updated = try storedParts(on: connection, messageID: "text-edit")
        #expect(updated.filter { $0.type != "text" } == original.filter { $0.type != "text" })
        let text = try #require(updated.first { $0.type == "text" })
        #expect(updated.filter { $0.type == "text" }.count == 1)
        #expect(text.content == InterruptedTurnRepairLogic.interruptedNote)
        if replacing {
            let oldText = try #require(original.first { $0.type == "text" })
            #expect(text.id == oldText.id)
            #expect(text.order == oldText.order)
        } else {
            let formerHead = try #require(original.first)
            #expect(text.order < formerHead.order)
        }
        let stored = try #require(bridge.loadMessageTailFull(sessionId: "owned", take: nil).first)
        #expect(stored.isFinished)
        #expect(stored.content == InterruptedTurnRepairLogic.interruptedNote)
    }

    @Test func rollsBackBodyAndEarlierTextChangeWhenLaterTextWriteFails() throws {
        let file = try newFixtureFile()
        let directory = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (database, connection) = try openFixture(at: file)
        defer { database.db = nil }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
        let waiting = SendStatusText.waitingForResponse(modelID: "rollback fixture", providerName: nil)
        let original = Message(id: "rollback", role: .assistant, content: waiting,
                               parts: [.text(waiting), .reasoning("payload"), .text(waiting)], isFinished: false)
        bridge.saveMessage(original, sessionId: "owned")
        let source = try #require(bridge.loadMessageTail(sessionId: "owned", take: nil).first)
        let expected = try storedParts(on: connection, messageID: original.id)
        let plan = try #require(InterruptedTurnRepairLogic.storageRepair(
            from: source, to: InterruptedTurnRepairLogic.repaired(source)))
        try connection.execute("""
            CREATE TRIGGER fixture_reject_repair_delete BEFORE DELETE ON message_parts
            WHEN OLD.message_id = 'rollback' AND OLD.type = 'text'
            BEGIN SELECT RAISE(ABORT, 'fixture prevents removal of second status'); END
            """)
        #expect(!bridge.persistInterruptedTurnRepair(plan, sessionId: "owned"))
        let persisted = try #require(bridge.loadMessageTailFull(sessionId: "owned", take: nil).first)
        #expect(!persisted.isFinished && !persisted.wasInterrupted)
        #expect(persisted.content == waiting)
        #expect(try storedParts(on: connection, messageID: original.id) == expected)
    }

    private struct StoredPartProbe: Equatable {
        let id: String
        let type: String
        let order: Int64
        let content: String?
        let tool: String?
        let arguments: String?
        let result: String?
        let callID: String?

        static func == (lhs: Self, rhs: Self) -> Bool {
            let left = [lhs.id, lhs.type, lhs.content, lhs.tool, lhs.arguments, lhs.result, lhs.callID]
            let right = [rhs.id, rhs.type, rhs.content, rhs.tool, rhs.arguments, rhs.result, rhs.callID]
            return lhs.order == rhs.order && left.map { $0.map { Data($0.utf8) } } == right.map { $0.map { Data($0.utf8) } }
        }
    }

    private func storedParts(on connection: Connection, messageID: String) throws -> [StoredPartProbe] {
        try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT id, type, sequence_order, content, tool_name, tool_args, tool_result, tool_call_id
            FROM message_parts WHERE message_id = ? ORDER BY sequence_order
            """, messageID)).map { row in
                let id = try #require(row[0] as? String)
                let type = try #require(row[1] as? String)
                let order = try #require(row[2] as? Int64)
                return StoredPartProbe(id: id, type: type, order: order, content: row[3] as? String,
                                       tool: row[4] as? String, arguments: row[5] as? String,
                                       result: row[6] as? String, callID: row[7] as? String)
            }
    }

    private func metadata(on connection: Connection, messageID: String) throws -> [String] {
        try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT created_at, reasoning, model_id, provider_id, prompt_tokens, completion_tokens, cost_usd
            FROM messages WHERE id = ?
            """, messageID)).flatMap { $0.map { String(describing: $0) } }
    }

    private func newFixtureFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupted-repair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent("fixture.sqlite")
        let template = DatabaseManager(inMemory: true)
        let templateConnection = try #require(template.db)
        try templateConnection.run("VACUUM INTO ?", file.path)
        #expect(FileManager.default.fileExists(atPath: file.path))
        return file
    }

    private func openFixture(at file: URL) throws -> (DatabaseManager, Connection) {
        let database = DatabaseManager(inMemory: true)
        let connection = try Connection(file.path)
        database.db = connection
        return (database, connection)
    }

    // Exercise the same pure Stop finalization helpers, not the UI/network action.
    private func stoppedMessage(text: String, waiting: String) -> Message {
        var message = Message(id: "stop", role: .assistant, content: waiting,
                              isStreaming: true, parts: [.text(text)], isFinished: false)
        message.finishInterrupted()
        let kept = MessageResponseMergeLogic.stoppedDisplayText(
            content: message.content, parts: message.parts, streamingText: text,
            finalText: nil, placeholder: "Fixture stop"
        )
        message.content = kept
        MessageResponseMergeLogic.upsertTextPart(&message.parts, text: kept)
        return message
    }

    private func expectFinished(_ messages: [Message], expected: [String: String]) throws {
        #expect(messages.count == expected.count)
        for (id, content) in expected {
            let message = try #require(messages.first { $0.id == id })
            #expect(message.isFinished && !message.isStreaming)
            #expect(message.wasInterrupted == (id != "done"))
            #expect(message.content.utf8.elementsEqual(content.utf8))
            let textParts = message.parts.compactMap { part -> String? in
                guard case .text(let text) = part else { return nil }
                return text
            }
            #expect(textParts.count == 1)
            #expect(textParts.first?.utf8.elementsEqual(content.utf8) == true)
            if id == "structured" {
                let first = try #require(message.parts.first)
                guard case .reasoning = first else {
                    Issue.record("the status repair must keep the reasoning segment before the answer")
                    continue
                }
            }
        }
    }
}

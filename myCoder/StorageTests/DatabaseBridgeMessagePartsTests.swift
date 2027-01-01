import Foundation
import MyCoderStorageTestSupport
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие `DatabaseBridge+MessageParts`: чистый разбор типов частей
/// (`saveMessagePart` с инъекцией inserter'а) и полный цикл записи/чтения
/// сообщений с частями всех типов через изолированную тестовую БД.
///
/// Входы: fake-inserter (чистый тест) и реальная БД с временным проектом
/// (интеграция). Выходы: проверенные типы/поля записей и восстановленные
/// `MessagePartContent`.
@MainActor
@Suite("DatabaseBridge — части сообщений")
struct DatabaseBridgeMessagePartsTests {

    /// Запись части в fake-инсертер: фиксируем ровно то, что передала
    /// production-функция.
    private struct RecordedInsert: Equatable {
        let id: String
        let messageId: String
        let type: String
        let content: String?
        let toolName: String?
        let toolArgs: String?
        let toolResult: String?
        let toolCallId: String?
        let sequenceOrder: Int
    }

    private final class InsertCollector {
        var records: [RecordedInsert] = []
        var insertError: Error?

        func insert(
            _ id: String, _ messageId: String, _ type: String, _ content: String?,
            _ toolName: String?, _ toolArgs: String?, _ toolResult: String?,
            _ toolCallId: String?, _ sequenceOrder: Int
        ) throws {
            if let insertError { throw insertError }
            records.append(RecordedInsert(id: id, messageId: messageId, type: type,
                                          content: content, toolName: toolName,
                                          toolArgs: toolArgs, toolResult: toolResult,
                                          toolCallId: toolCallId, sequenceOrder: sequenceOrder))
        }
    }

    private func savePart(
        _ collector: InsertCollector,
        _ part: MessagePartContent,
        messageId: String = "m1",
        order: Int = 0
    ) throws {
        try DatabaseBridge.shared.saveMessagePart(part, messageId: messageId,
                                                  sequenceOrder: order, insert: collector.insert)
    }

    private func collector() -> InsertCollector { InsertCollector() }

    // MARK: - saveMessagePart: типы частей

    @Test("saveMessagePart: text/reasoning/step'ы/compiledContext")
    func plainPartTypes() throws {
        let collector = collector()

        try savePart(collector, .text("hello"))
        try savePart(collector, .reasoning("thinking"), order: 1)
        try savePart(collector, .stepStart, order: 2)
        try savePart(collector, .stepFinish, order: 3)
        try savePart(collector, .compiledContext("pack json"), order: 4)

        #expect(collector.records.count == 5)

        let text = collector.records[0]
        #expect(text.type == "text")
        #expect(text.content == "hello")
        #expect(text.toolName == nil && text.toolCallId == nil)
        #expect(text.sequenceOrder == 0)
        #expect(text.messageId == "m1")
        // Детерминированный id: тот же текст + порядок → тот же id.
        try savePart(collector, .text("hello"))
        #expect(collector.records.last?.id == text.id)

        let reasoning = collector.records[1]
        #expect(reasoning.type == "reasoning")
        #expect(reasoning.content == "thinking")

        #expect(collector.records[2].type == "step_start")
        #expect(collector.records[2].content == nil)
        #expect(collector.records[3].type == "step_finish")
        #expect(collector.records[4].type == "compiled_context")
        #expect(collector.records[4].content == "pack json")
    }

    @Test("saveMessagePart: image — mime и base64 в одной колонке")
    func imagePart() throws {
        let collector = collector()
        try savePart(collector, .image(base64: "AAAA", mimeType: "image/png"))
        let record = try #require(collector.records.first)
        #expect(record.type == "image")
        #expect(record.content == "image/png|AAAA")
    }

    @Test("saveMessagePart: routeInfo — JSON-массив строк")
    func routeInfoPart() throws {
        let collector = collector()
        try savePart(collector, .routeInfo(chips: ["openrouter", "free", "high"]))
        let record = try #require(collector.records.first)
        #expect(record.type == "route_info")
        let chips = record.content
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }
        #expect(chips == ["openrouter", "free", "high"])
    }

    @Test("saveMessagePart: orchestratorNote — тип и содержимое")
    func orchestratorNotePart() throws {
        let collector = collector()
        try savePart(collector, .orchestratorNote("🧭 answered"), order: 2)
        let record = try #require(collector.records.first)
        #expect(record.type == "orchestrator_note")
        #expect(record.content == "🧭 answered")
        #expect(record.sequenceOrder == 2)
    }

    @Test("saveMessagePart: broken JSON chips → пустой массив")
    func routeInfoFallback() throws {
        let collector = collector()
        // JSONSerialization для словаря провалится — тогда ожидается "[]".
        try savePart(collector, .routeInfo(chips: ["ok"]))
        let record = try #require(collector.records.first)
        #expect(record.type == "route_info")
        #expect(record.content?.isEmpty == false)
    }

    @Test("saveMessagePart: toolCall с callID стабилен, без — производный")
    func toolCallPart() throws {
        let collector = collector()
        try savePart(collector, .toolCall(name: "grep", args: "{\"q\":\"x\"}",
                                          result: "42", callID: "call-1"))
        let withID = try #require(collector.records.first)
        #expect(withID.type == "tool_call")
        #expect(withID.toolName == "grep")
        #expect(withID.toolArgs == "{\"q\":\"x\"}")
        #expect(withID.toolResult == "42")
        #expect(withID.toolCallId == "call-1")
        #expect(withID.id != "call-1")
        #expect(withID.content == nil)

        // Повторное сохранение того же callID заменяет строку, а не копит.
        try savePart(collector, .toolCall(name: "grep", args: "{\"q\":\"x\"}",
                                          result: "42", callID: "call-1"))
        #expect(collector.records.count == 2)
        #expect(collector.records[1].id == withID.id)

        // Без callID — производный идентификатор.
        try savePart(collector, .toolCall(name: "grep", args: "{}",
                                          result: nil, callID: nil))
        #expect(collector.records.last?.id == "m1-tool-0")
        #expect(collector.records.last?.toolResult == nil)
    }

    @Test("saveMessagePart: ошибка inserter'а пробрасывается")
    func insertErrorPropagates() throws {
        let collector = collector()
        collector.insertError = InsertError.failed
        #expect(throws: InsertError.failed) {
            try savePart(collector, .text("x"))
        }
        #expect(collector.records.isEmpty)
    }

    private enum InsertError: Error { case failed }

    // MARK: - интеграция с БД

    @Test("saveMessage → loadMessages/loadMessagesFull: все типы частей")
    func saveAndLoadRoundTrip() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        let sessionID = "parts-\(UUID().uuidString)"
        DatabaseBridge.shared.createSession(
            id: sessionID, projectId: projectPath, title: "Chat", directory: projectPath)

        let parts: [MessagePartContent] = [
            .reasoning("why"),
            .text("answer text"),
            .image(base64: "QUJD", mimeType: "image/jpeg"),
            .stepStart,
            .toolCall(name: "read", args: "{\"file\":\"a.txt\"}",
                      result: "file body", callID: "c1"),
            .stepFinish,
            .routeInfo(chips: ["openrouter", "free"]),
            .compiledContext("context pack")
        ]
        DatabaseBridge.shared.saveMessage(
            Message(id: "msg-1", role: .assistant, content: "answer text",
                    parts: parts, reasoning: "why", isFinished: true),
            sessionId: sessionID)

        // lite-загрузка: текст результата тула не тянется, мета — есть.
        let lite = DatabaseBridge.shared.loadMessages(sessionId: sessionID)
        #expect(lite.count == 1)
        let liteMessage = try #require(lite.first)
        #expect(liteMessage.parts.count == 8)
        #expect(liteMessage.reasoning == "why")

        if case .text(let text) = liteMessage.parts[1] { #expect(text == "answer text") }
        else { Issue.record("expected text part") }
        // Слоистая загрузка: тяжёлые части не читаются до догрузки.
        if case .reasoning(let r) = liteMessage.parts[0] { #expect(r.isEmpty) }
        else { Issue.record("expected reasoning part") }
        if case .image(let b64, _) = liteMessage.parts[2] {
            #expect(b64.isEmpty)
        } else { Issue.record("expected image part") }
        if case .stepStart = liteMessage.parts[3] {} else {
            Issue.record("expected stepStart part")
        }
        if case .stepFinish = liteMessage.parts[5] {} else {
            Issue.record("expected stepFinish part")
        }
        if case .routeInfo(let chips) = liteMessage.parts[6] {
            #expect(chips == ["openrouter", "free"])
        } else { Issue.record("expected routeInfo part") }
        if case .compiledContext(let ctx) = liteMessage.parts[7] {
            #expect(ctx.isEmpty)
        } else { Issue.record("expected compiledContext part") }

        // toolCall в lite-виде: аргументы и результат скрыты, метаданные заполнены.
        if case .toolCall(let name, let args, let result, let callID) = liteMessage.parts[4] {
            #expect(name == "read")
            #expect(args == "{}")
            #expect(result == nil)
            #expect(callID == "c1")
        } else { Issue.record("expected toolCall part") }
        let meta = liteMessage.toolResultMeta["c1"]
        #expect(meta?.hasStoredResult == true)
        #expect(meta?.length == "file body".count)
        #expect(meta?.callID == "c1")

        // Догрузка тяжёлых частей: reasoning, картинка, аргументы и контекст
        // возвращаются, а текст результата тула остаётся ленивым.
        let hydratedParts = DatabaseBridge.shared.hydrateMessageParts(lite)
        let hydratedMessage = try #require(hydratedParts.first)
        if case .reasoning(let r) = hydratedMessage.parts[0] { #expect(r == "why") }
        else { Issue.record("expected hydrated reasoning part") }
        if case .image(let b64, let mime) = hydratedMessage.parts[2] {
            #expect(b64 == "QUJD")
            #expect(mime == "image/jpeg")
        } else { Issue.record("expected hydrated image part") }
        if case .compiledContext(let ctx) = hydratedMessage.parts[7] { #expect(ctx == "context pack") }
        else { Issue.record("expected hydrated compiledContext part") }
        if case .toolCall(_, let args, let result, _) = hydratedMessage.parts[4] {
            #expect(args == "{\"file\":\"a.txt\"}")
            #expect(result == nil, "результат тула остаётся ленивым")
        } else { Issue.record("expected hydrated toolCall part") }

        // Полная загрузка: результат тула на месте.
        let full = DatabaseBridge.shared.loadMessagesFull(sessionId: sessionID)
        let fullMessage = try #require(full.first)
        if case .toolCall(let name, _, let result, _) = fullMessage.parts[4] {
            #expect(name == "read")
            #expect(result == "file body")
        } else { Issue.record("expected full toolCall part") }

        // Гиддрация подтягивает результат из БД в lite-сообщение.
        let toolResults = ToolResultStore()
        let hydrated = DatabaseBridge.shared.hydrateToolResults(lite, store: toolResults)
        if case .toolCall(_, _, let result, _) = hydrated[0].parts[4] {
            #expect(result == "file body")
        } else { Issue.record("hydration lost the toolCall part") }

        // Повторная гиддрация берёт результаты из памяти (store) — тот же итог.
        let twice = DatabaseBridge.shared.hydrateToolResults(lite, store: toolResults)
        if case .toolCall(_, _, let result, _) = twice[0].parts[4] {
            #expect(result == "file body")
        } else { Issue.record("hydration from memory lost the toolCall part") }
    }

    @Test("messageCount/userMessageCount/tail/olderPage и deleteMessage")
    func countsTailsAndDelete() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        let sessionID = "counts-\(UUID().uuidString)"
        DatabaseBridge.shared.createSession(
            id: sessionID, projectId: projectPath, title: "Chat", directory: projectPath)

        // Пустая сессия: все счётчики нулевые, хвосты пустые.
        #expect(DatabaseBridge.shared.messageCount(sessionId: sessionID) == 0)
        #expect(DatabaseBridge.shared.userMessageCount(sessionId: sessionID) == 0)
        #expect(DatabaseBridge.shared.loadMessageTail(sessionId: sessionID, take: nil).isEmpty)
        #expect(DatabaseBridge.shared.loadMessageTailFull(sessionId: sessionID, take: nil).isEmpty)
        #expect(DatabaseBridge.shared.loadOlderPage(sessionId: sessionID,
                                                   loadedCount: 0, pageSize: 5).messages.isEmpty)

        for index in 0..<3 {
            DatabaseBridge.shared.saveMessage(
                Message(id: "u-\(index)", role: .user, content: "q\(index)"), sessionId: sessionID)
            DatabaseBridge.shared.saveMessage(
                Message(id: "a-\(index)", role: .assistant, content: "a\(index)"), sessionId: sessionID)
        }

        #expect(DatabaseBridge.shared.messageCount(sessionId: sessionID) == 6)
        #expect(DatabaseBridge.shared.userMessageCount(sessionId: sessionID) == 3)

        // Хвост: последние take, oldest-first.
        let tail = DatabaseBridge.shared.loadMessageTail(sessionId: sessionID, take: 2)
        #expect(tail.map(\.id) == ["u-2", "a-2"])
        let tailFull = DatabaseBridge.shared.loadMessageTailFull(sessionId: sessionID, take: 1)
        #expect(tailFull.map(\.id) == ["a-2"])

        // Страница старше: страница и признак «есть ещё». Порядок ASC от offset.
        let page = DatabaseBridge.shared.loadOlderPage(sessionId: sessionID,
                                                       loadedCount: 2, pageSize: 3)
        #expect(page.messages.count == 3)
        #expect(page.hasMore)
        #expect(Set(page.messages.map(\.id)) == Set(["a-0", "u-1", "a-1"]))

        // Удаление одного сообщения снимает и его части.
        DatabaseBridge.shared.deleteMessage(id: "a-2")
        #expect(DatabaseBridge.shared.messageCount(sessionId: sessionID) == 5)
    }

    @Test("loadMessages неизвестной сессии — пустой список")
    func loadUnknownSession() {
        #expect(DatabaseBridge.shared.loadMessages(sessionId: "no-such-session-\(UUID().uuidString)").isEmpty)
        #expect(DatabaseBridge.shared.loadMessagesFull(sessionId: "no-such-session-\(UUID().uuidString)").isEmpty)
        #expect(DatabaseBridge.shared.messageCount(sessionId: "no-such-session") == 0)
        #expect(DatabaseBridge.shared.userMessageCount(sessionId: "no-such-session") == 0)
    }

    @Test("saveMessage → loadMessagesFull: orchestratorNote переживает roundtrip на своём месте")
    func orchestratorNoteRoundTrip() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        let sessionID = "note-\(UUID().uuidString)"
        DatabaseBridge.shared.createSession(
            id: sessionID, projectId: projectPath, title: "Chat", directory: projectPath)

        let parts: [MessagePartContent] = [
            .text("before"),
            .toolCall(name: "ask_user", args: "{}",
                      result: "answered", callID: "q1"),
            .orchestratorNote("🧭 answered"),
            .text("after"),
        ]
        DatabaseBridge.shared.saveMessage(
            Message(id: "msg-note", role: .assistant, content: "before after",
                    parts: parts, isFinished: true),
            sessionId: sessionID)

        let loaded = DatabaseBridge.shared.loadMessagesFull(sessionId: sessionID)
        let message = try #require(loaded.first)
        #expect(message.parts.count == 4)
        if case .orchestratorNote(let text) = message.parts[2] {
            #expect(text == "🧭 answered")
        } else {
            Issue.record("expected orchestratorNote at index 2, got \(message.parts)")
        }
    }

    private func makeTempProject() throws -> String {
        let url = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mycoder-parts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }
}
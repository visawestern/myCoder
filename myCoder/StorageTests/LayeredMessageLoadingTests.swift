import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Слоистая загрузка чата: первая загрузка читает только текст, тяжёлые
/// части (reasoning, аргументы тулов, контекст) приходят по запросу
/// `hydrateMessageParts`, а тексты результатов тулов остаются ленивыми.
@Suite("Слоистая загрузка сообщений (чаты грузятся слоями)")
struct LayeredMessageLoadingTests {

    private func makeDB() throws -> DatabaseManager {
        let db = DatabaseManager(inMemory: true)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "ответ")
        try db.insertMessagePart(
            id: "p-text", messageId: "m1", type: "text",
            content: "видимый текст", toolName: nil, toolArgs: nil,
            toolResult: nil, toolCallId: nil, sequenceOrder: 0)
        try db.insertMessagePart(
            id: "p-reasoning", messageId: "m1", type: "reasoning",
            content: "длинное рассуждение", toolName: nil, toolArgs: nil,
            toolResult: nil, toolCallId: nil, sequenceOrder: 1)
        try db.insertMessagePart(
            id: "p-tool", messageId: "m1", type: "tool_call",
            content: nil, toolName: "write_file",
            toolArgs: #"{"path":"a","content":"тело"}"#,
            toolResult: "результат", toolCallId: "c1", sequenceOrder: 2)
        try db.insertMessagePart(
            id: "p-ctx", messageId: "m1", type: "compiled_context",
            content: "собранный контекст", toolName: nil, toolArgs: nil,
            toolResult: nil, toolCallId: nil, sequenceOrder: 3)
        return db
    }

    private func isReasoning(_ part: MessagePartContent, empty: Bool) -> Bool {
        guard case .reasoning(let text) = part else { return false }
        return empty ? text.isEmpty : !text.isEmpty
    }

    private func toolArgs(_ part: MessagePartContent) -> String? {
        guard case .toolCall(_, let args, _, _) = part else { return nil }
        return args
    }

    private func isCompiledContext(_ part: MessagePartContent, empty: Bool) -> Bool {
        guard case .compiledContext(let text) = part else { return false }
        return empty ? text.isEmpty : !text.isEmpty
    }

    @Test("Первая загрузка: текст есть, внутренности спойлеров и контекст не читаются")
    func firstLoadKeepsOnlyText() throws {
        let bridge = DatabaseBridge(db: try makeDB())
        let loaded = bridge.loadMessages(sessionId: "s1")
        #expect(loaded.count == 1)
        let lite = try #require(loaded.first)
        #expect(lite.parts.contains { if case .text(let value) = $0 { return value == "видимый текст" }; return false })
        #expect(lite.parts.contains { isReasoning($0, empty: true) },
                "reasoning не читается до раскрытия спойлера")
        #expect(lite.parts.contains { self.toolArgs($0) == "{}" },
                "аргументы тула не тащатся в первой загрузке")
        #expect(lite.parts.contains { isCompiledContext($0, empty: true) },
                "собранный контекст не читается до открытия деталей")
        // Метаданные результата тула есть, а самого текста нет.
        #expect(lite.toolResultMeta["c1"]?.hasStoredResult == true)
    }

    @Test("Lite history pages load all visible parts in a bounded number of SQLite statements")
    func liteHistoryBatchesPartsForPage() throws {
        let db = DatabaseManager(inMemory: true)
        let connection = try #require(db.db)
        for index in 0..<5 {
            let id = "page-\(index)"
            try db.insertMessage(id: id, sessionId: "page", role: "assistant",
                                 content: "message \(index)", isFinished: index != 2)
            try db.insertMessagePart(id: "\(id)-reasoning", messageId: id, type: "reasoning",
                                     content: "heavy", sequenceOrder: 1)
            try db.insertMessagePart(id: "\(id)-text", messageId: id, type: "text",
                                     content: "visible \(index)", sequenceOrder: 0)
        }
        try db.insertMessage(id: "outside", sessionId: "other", role: "assistant", content: "other chat")

        let bridge = DatabaseBridge(db: db)
        var statements = 0
        connection.trace { _ in statements += 1 }
        let page = bridge.loadMessages(sessionId: "page", limit: 3, offset: 1)
        connection.trace(nil)

        let hasBoundedQueryCount = statements == 1 || statements == 2
        #expect(hasBoundedQueryCount, "Expected one or two statements, observed \(statements)")
        #expect(page.map(\.id) == ["page-1", "page-2", "page-3"])
        #expect(page.map(\.isFinished) == [true, false, true])
        for (index, message) in page.enumerated() {
            #expect(message.parts.count == 2)
            let first = try #require(message.parts.first)
            let second = try #require(message.parts.dropFirst().first)
            guard case .text(let visible) = first, case .reasoning(let hidden) = second else {
                Issue.record("Expected the visible text first, followed by a lazy reasoning placeholder")
                continue
            }
            #expect(visible == "visible \(index + 1)")
            #expect(hidden.isEmpty)
        }
    }

    @Test("Hydrate возвращает reasoning, аргументы и контекст, не трогая результаты тулов")
    func hydrationFillsHeavyParts() throws {
        let bridge = DatabaseBridge(db: try makeDB())
        let loaded = bridge.loadMessages(sessionId: "s1")
        let hydrated = bridge.hydrateMessageParts(loaded)
        let full = try #require(hydrated.first)
        #expect(full.parts.contains { isReasoning($0, empty: false) })
        #expect(full.parts.contains { (self.toolArgs($0) ?? "").contains("тело") })
        #expect(full.parts.contains { isCompiledContext($0, empty: false) })
        // Результат тула по-прежнему ленивый.
        #expect(full.parts.contains {
            if case .toolCall(_, _, let result, _) = $0 { return result == nil }
            return false
        })
    }

    @Test("Hydrate идемпотентен и не портит уже загруженное")
    func hydrationIsIdempotent() throws {
        let bridge = DatabaseBridge(db: try makeDB())
        let loaded = bridge.loadMessages(sessionId: "s1")
        let once = bridge.hydrateMessageParts(loaded)
        let twice = bridge.hydrateMessageParts(once)
        func reasoningTexts(_ messages: [Message]) -> [String] {
            messages.flatMap { message in
                message.parts.compactMap { part -> String? in
                    if case .reasoning(let text) = part { return text }
                    return nil
                }
            }
        }
        #expect(reasoningTexts(once) == reasoningTexts(twice))
        #expect(once.map(\.parts.count) == twice.map(\.parts.count))
    }
}

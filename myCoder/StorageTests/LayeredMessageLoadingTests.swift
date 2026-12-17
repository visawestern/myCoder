import Foundation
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

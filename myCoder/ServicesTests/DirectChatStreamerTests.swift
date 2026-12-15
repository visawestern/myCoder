import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Direct chat streaming")
struct DirectChatStreamerTests {

    @Test("Text deltas accumulate in order")
    func textDeltasAccumulate() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"content":"При"}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"content":"вет"}}]}"#)

        #expect(accumulator.content == "Привет")
    }

    @Test("Reasoning deltas are kept apart from the answer")
    func reasoningStaysSeparate() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"reasoning_content":"думаю "}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"reasoning_content":"дальше"}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"content":"Ответ"}}]}"#)

        #expect(accumulator.reasoning == "думаю дальше")
        #expect(accumulator.content == "Ответ")
    }

    @Test("[DONE] closes the stream and still reports the collected text")
    func doneMarker() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"content":"Готово"}}]}"#)
        let update = accumulator.ingest("data: [DONE]")

        #expect(update?.content == "Готово")
    }

    @Test("The usage block of the final event is captured")
    func usageCapture() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":5}}"#)

        #expect(accumulator.usage?.promptTokens == 12)
        #expect(accumulator.usage?.completionTokens == 5)
    }

    @Test("Cumulative message chunks replace text instead of doubling it")
    func cumulativeChunksDoNotDuplicate() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"message":{"content":"При"}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"message":{"content":"Привет"}}]}"#)

        #expect(accumulator.content == "Привет")
    }

    @Test("Array-shaped content blocks are joined")
    func arrayContentBlocks() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"content":[{"type":"text","text":"раз "},{"type":"text","text":"два"}]}}]}"#)

        #expect(accumulator.content == "раз два")
    }

    @Test("A provider that ignored stream:true is parsed as a normal response")
    func nonStreamingFallback() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"{"choices":[{"message":{"content":"Обычный ответ"}}]}"#)

        #expect(accumulator.sawDataLine == false)
        #expect(accumulator.fallbackResult(contextBytes: 0)?.content == "Обычный ответ")
    }

    @Test("An empty stream is reported as empty, not as a valid answer")
    func emptyStream() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"content":""}}]}"#)

        #expect(accumulator.isEmpty)
    }

    // MARK: - Edge/failing branches (coverage 2026-11-24)

    @Test("textValue: пустой/нестроковый/без text и content — nil")
    func textValueNilVariants() {
        #expect(DirectChatStreamAccumulator.textValue(nil) == nil)
        #expect(DirectChatStreamAccumulator.textValue(42) == nil)
        #expect(DirectChatStreamAccumulator.textValue([["type": "image"]]) == nil)
        #expect(DirectChatStreamAccumulator.textValue([[String: Any]]()) == nil)
    }

    @Test("textValue: block с content вместо text —_value")
    func textValueContentBlock() {
        let raw: [[String: Any]] = [["type": "text", "content": "через content"]]
        #expect(DirectChatStreamAccumulator.textValue(raw) == "через content")
    }

    @Test("ingest: комментарии и пустые строки игнорируются, счётчик data не трогают")
    func ingestCommentsIgnored() {
        var accumulator = DirectChatStreamAccumulator()
        #expect(accumulator.ingest("") == nil)
        #expect(accumulator.ingest("   ") == nil)
        #expect(accumulator.ingest(": keep-alive") == nil)
        #expect(accumulator.sawDataLine == false)
        #expect(accumulator.rawEvents.isEmpty)
    }

    @Test("ingest: не-data строка копится в rawText, fallbackResult парсит её")
    func ingestNonDataAccumulates() {
        var accumulator = DirectChatStreamAccumulator()
        #expect(accumulator.ingest("musrubbish") == nil)
        #expect(accumulator.fallbackResult(contextBytes: 0) == nil) // мусор — не JSON
        #expect(accumulator.sawDataLine == false)
    }

    @Test("ingest: Ollama-native message без choices — текст виден")
    func ingestOllamaShape() {
        var accumulator = DirectChatStreamAccumulator()
        let update = accumulator.ingest(#"data: {"message":{"content":"Ollama отвечает"}}"#)
        #expect(update?.content == "Ollama отвечает")
        #expect(accumulator.content == "Ollama отвечает")
    }

    @Test("ingest: невалидный JSON data — тихо игнорируется")
    func ingestInvalidJSON() {
        var accumulator = DirectChatStreamAccumulator()
        #expect(accumulator.ingest("data: {не json}") == nil)
        #expect(accumulator.rawEvents == ["{не json}"])
    }

    @Test("result и snapshot: reasoning пустой → nil, usage/rawEvents проходят")
    func resultAndSnapshot() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"content":"Ответ"}}]}"#)
        let result = accumulator.result()
        #expect(result.content == "Ответ")
        #expect(result.reasoning == nil)
        #expect(result.rawEvents.count == 1)
    }
}

import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие DirectChatStreamAccumulator: разбор SSE, дельты, [DONE], usage,
/// fallback для не-SSE ответов.
@MainActor
@Suite("DirectChatStreamAccumulator — разбор SSE-потока")
struct DirectChatStreamAccumulatorTests {

    @Test("ingest: дельта content через choices[0].delta")
    func deltaContent() {
        var acc = DirectChatStreamAccumulator()
        let u1 = acc.ingest(#"data: {"choices":[{"delta":{"content":"Hello"}}]}"#)
        #expect(u1?.content == "Hello")
        let u2 = acc.ingest(#"data: {"choices":[{"delta":{"content":" world"}}]}"#)
        #expect(u2?.content == "Hello world")
        #expect(acc.sawDataLine)
    }

    @Test("ingest: reasoning через reasoning_content")
    func deltaReasoning() {
        var acc = DirectChatStreamAccumulator()
        let u = acc.ingest(#"data: {"choices":[{"delta":{"reasoning_content":"think"}}]}"#)
        #expect(u?.reasoning == "think")
        #expect(acc.visibleReasoning == "think")
        #expect(acc.result().reasoning == "think")
    }

    @Test("ingest: [DONE] возвращает снапшот")
    func done() {
        var acc = DirectChatStreamAccumulator()
        _ = acc.ingest(#"data: {"choices":[{"delta":{"content":"ok"}}]}"#)
        let done = acc.ingest("data: [DONE]")
        #expect(done != nil)
        #expect(done?.content == "ok")
    }

    @Test("ingest: полное сообщение заменяет (не дополняет)")
    func fullMessageReplaces() {
        var acc = DirectChatStreamAccumulator()
        _ = acc.ingest(#"data: {"choices":[{"delta":{"content":"part"}}]}"#)
        let full = acc.ingest(#"data: {"choices":[{"message":{"content":"whole"}}]}"#)
        #expect(full?.content == "whole")
        #expect(acc.content == "whole")
    }

    @Test("ingest: Ollama-форма message")
    func ollamaMessage() {
        var acc = DirectChatStreamAccumulator()
        let u = acc.ingest(#"data: {"message":{"content":"hi","thinking":"hmm"}}"#)
        #expect(u?.content == "hi")
        #expect(u?.reasoning == "hmm")
    }

    @Test("ingest: usage из data")
    func usageParsing() {
        var acc = DirectChatStreamAccumulator()
        let u = acc.ingest(#"data: {"choices":[{"delta":{"content":"x"}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#)
        #expect(u?.usage?.promptTokens == 10)
        #expect(u?.usage?.completionTokens == 5)
    }

    @Test("ingest: комментарии и пустые линии игнорируются")
    func ignoresCommentsAndEmpty() {
        var acc = DirectChatStreamAccumulator()
        #expect(acc.ingest("") == nil)
        #expect(acc.ingest(": keep-alive") == nil)
        #expect(acc.ingest("   ") == nil)
        #expect(acc.isEmpty)
    }

    @Test("ingest: не-SSE строки копятся в rawText")
    func rawTextAccumulates() {
        var acc = DirectChatStreamAccumulator()
        #expect(acc.ingest("not sse") == nil)
        #expect(acc.ingest("{\"content\":\"x\"}") == nil)
        #expect(acc.rawText.contains("not sse"))
    }

    @Test("fallbackResult: парсит не-SSE JSON")
    func fallbackResult() {
        var acc = DirectChatStreamAccumulator()
        _ = acc.ingest(#"{"choices":[{"message":{"content":"plain answer"}}]}"#)
        let result = acc.fallbackResult(contextBytes: 0)
        #expect(result?.content == "plain answer")
        #expect(!acc.sawDataLine)
    }

    @Test("ingest: data: с невалидным JSON → nil без краша")
    func invalidDataJSON() {
        var acc = DirectChatStreamAccumulator()
        #expect(acc.ingest("data: {not valid json}") == nil)
        #expect(acc.ingest("data: ") == nil)
        #expect(acc.rawEvents == ["{not valid json}"])
    }

    @Test("fallbackResult: без rawText → nil")
    func fallbackNone() {
        let acc = DirectChatStreamAccumulator()
        #expect(acc.fallbackResult(contextBytes: 0) == nil)
    }

    @Test("textValue: строка и массив блоков")
    func textValueCases() {
        #expect(DirectChatStreamAccumulator.textValue("hi") == "hi")
        #expect(DirectChatStreamAccumulator.textValue([["type": "text", "text": "a"], ["text": "b"]]) == "ab")
        #expect(DirectChatStreamAccumulator.textValue([["type": "image"]]) == nil)
        #expect(DirectChatStreamAccumulator.textValue(nil) == nil)
        #expect(DirectChatStreamAccumulator.textValue(42) == nil)
    }

    @Test("result: полный результат и rawEvents")
    func resultAggregates() {
        var acc = DirectChatStreamAccumulator()
        _ = acc.ingest(#"data: {"choices":[{"delta":{"content":"a"}}]}"#)
        let r = acc.result()
        #expect(r.content == "a")
        #expect(r.rawEvents.count == 1)
        #expect(r.rawEvents[0].contains("a"))
    }

    @Test("isEmpty: true только когда нет контента и рассуждений")
    func isEmptyCases() {
        var acc = DirectChatStreamAccumulator()
        #expect(acc.isEmpty)
        _ = acc.ingest(#"data: {"choices":[{"delta":{"content":" "}}]}"#)
        #expect(acc.isEmpty)
        _ = acc.ingest(#"data: {"choices":[{"delta":{"content":"x"}}]}"#)
        #expect(!acc.isEmpty)
    }
}

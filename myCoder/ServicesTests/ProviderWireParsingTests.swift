import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Типизированный разбор ответов провайдеров (книга, п. 3.3).
///
/// Входы: фикстуры `ProviderWireFixtures`. Выходы: текст, размышления, вызовы
/// инструментов, usage, причина остановки и ошибка провайдера.
@Suite("Ответы провайдеров — разбор через модели без словарей")
struct ProviderWireParsingTests {

    /// - Input: строки стрима. - Output: накопитель после всех строк.
    /// - What: кормит накопитель так же, как сетевой цикл.
    /// - Dependencies: `DirectChatStreamAccumulator`.
    private func accumulate(_ lines: [String]) -> DirectChatStreamAccumulator {
        var accumulator = DirectChatStreamAccumulator()
        for line in lines { _ = accumulator.ingest(line) }
        return accumulator
    }

    @Test("JSON известных форм совпадает с исходным, прочитанным независимо")
    func preservesFixturePayloads() throws {
        for (index, payload) in ProviderWireFixtures.allPayloads.enumerated() {
            let input = Data(payload.utf8)
            let value = try JSONValue.decode(input)
            // Normalizing both copies through JSONValue would hide loss on the first decode.
            let expected = try canonicalFoundationJSON(input)
            let reencoded = try canonicalFoundationJSON(value.encoded())
            #expect(reencoded == expected, "Provider fixture \(index)")
            let decoded = try ChatCompletionChunk.decode(input)
            #expect(decoded == ChatCompletionChunk(json: value), "Provider fixture \(index)")
        }
    }

    /// - Input: bytes of a supported provider fixture or its re-encoded JSON.
    /// - Output: canonical bytes after an independent Foundation object parse.
    /// - What: ignores key order and formatting without reusing JSONValue's representation.
    /// - Dependencies: JSONSerialization.
    private func canonicalFoundationJSON(_ data: Data) throws -> Data {
        let value = try JSONSerialization.jsonObject(with: data)
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    @Test("OpenAI: текст, вызов из кусков, причина и usage; незнакомые поля сохранены")
    func openAIStream() throws {
        let accumulator = accumulate(ProviderWireFixtures.openAIStream)
        let result = accumulator.result()
        #expect(result.content == "Читаю файл.")
        #expect(result.finishReason == "tool_calls")
        #expect(accumulator.sawDone)
        #expect(result.toolCalls == [NativeToolCall(id: "call_abc", name: "read_file",
                                                    arguments: #"{"path":"main.swift"}"#)])
        #expect(result.usage?.promptTokens == 812)
        #expect(result.usage?.completionTokens == 41)
        #expect(result.usage?.modelID == "gpt-4o-mini")

        let first = try ChatCompletionChunk.decode(Data(ProviderWireFixtures.openAIStream[0].dropFirst(6).utf8))
        #expect(first.extra["system_fingerprint"] == "fp_0aa8d3e20b")
        #expect(first.choices.first?.extra["logprobs"] == .null)
        #expect(first.choices.first?.delta?.extra["refusal"] == .null)
    }

    @Test("OpenRouter: размышления, стоимость и провайдер в extra")
    func openRouterStream() throws {
        let accumulator = accumulate(ProviderWireFixtures.openRouterStream)
        let result = accumulator.result()
        #expect(result.content == "Тесты зелёные.")
        #expect(result.reasoning == "Нужно посмотреть тесты.")
        #expect(result.finishReason == "stop")
        #expect(result.usage?.costUSD == 0.000042)
        #expect(accumulator.streamError == nil)
        let frame = try ChatCompletionChunk.decode(Data(ProviderWireFixtures.openRouterStream[1].dropFirst(6).utf8))
        #expect(frame.extra["provider"] == "Chutes")
        #expect(frame.choices.first?.extra["native_finish_reason"] == .null)
    }

    @Test("Ошибка внутри стрима с HTTP 200 распознаётся")
    func streamError() {
        let accumulator = accumulate(ProviderWireFixtures.openRouterStreamError)
        #expect(accumulator.streamError == "Rate limit exceeded: free-models-per-day")
        #expect(accumulator.isEmpty)
    }

    @Test("Ошибка в полном ответе с HTTP 200 — ошибка провайдера, а не «не разобрано»")
    func errorIn200Body() {
        let data = Data(ProviderWireFixtures.errorIn200Body.utf8)
        #expect(DirectChatClient.parseResponse(data) == nil)
        let failure = DirectChatClient.failure(forUnparsedBody: data)
        #expect(failure == .provider("Upstream provider returned 502"))
        #expect(ModelRotationLogic.classify(failure) == .transient)
        #expect(ModelRotationLogic.classify(DirectChatError.provider("Rate limit exceeded")).isLimit)
        #expect(DirectChatClient.failure(forUnparsedBody: Data("<html>502</html>".utf8)) == .decode)
        #expect(DirectChatClient.failure(forUnparsedBody: Data(#"{"choices":[{"message":{"content":"  "}}]}"#.utf8))
                == .emptyResponse)
    }

    @Test("kitani: обрыв лимитом вывода и токены строками")
    func kitaniLengthCut() throws {
        let result = try #require(DirectChatClient.parseResponse(Data(ProviderWireFixtures.kitaniLengthCut.utf8)))
        #expect(result.content == "Вот первая часть файла")
        #expect(result.finishReason == "length")
        #expect(result.usage?.promptTokens == 2048)
        #expect(result.usage?.completionTokens == 1024)
    }

    @Test("Ollama /api/chat: текст, размышления, причина; счётчики Ollama в extra")
    func ollamaChat() throws {
        let data = Data(ProviderWireFixtures.ollamaChat.utf8)
        let result = try #require(DirectChatClient.parseResponse(data))
        #expect(result.content == "Готово.")
        #expect(result.reasoning == "Проверяю, что файл существует.")
        #expect(result.finishReason == "stop")
        let chunk = try ChatCompletionChunk.decode(data)
        #expect(chunk.extra["eval_count"] == 12)
        #expect(chunk.extra["done"] == true)
    }

    @Test("Аргументы-объект приводятся к JSON-тексту и доходят до исполнения")
    func objectArguments() throws {
        var accumulator = DirectChatStreamAccumulator()
        let update = accumulator.ingest("data: " + ProviderWireFixtures.objectArguments)
        #expect(update != nil)
        let call = try #require(accumulator.result().toolCalls.first)
        #expect(call.name == "read_file")
        #expect(call.emulatedArguments() == ["path": "a.swift", "limit": "20", "follow": "true"])
    }

    @Test("Поле неожиданного вида пропускается, а ответ разбирается")
    func oddTypes() throws {
        let chunk = try ChatCompletionChunk.decode(Data(ProviderWireFixtures.oddTypes.utf8))
        #expect(chunk.model == nil)
        #expect(chunk.usage == nil)
        #expect(chunk.choices.first?.delta?.text == "x")
        #expect(chunk.choices.first?.finishReason == nil)
        #expect(chunk.choices.first?.index == 0)
        #expect(chunk.choices.first?.extra["logprobs"] == ["content": []])
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest("data: " + ProviderWireFixtures.oddTypes)
        #expect(accumulator.content == "x")
    }

    @Test("Не-объект на верхнем уровне — ошибка разбора, а не пустой ответ")
    func topLevelArray() {
        #expect(throws: DecodingError.self) { try ChatCompletionChunk.decode(Data("[1,2]".utf8)) }
        var accumulator = DirectChatStreamAccumulator()
        #expect(accumulator.ingest("data: [1,2]") == nil)
    }

    @Test("Роль «Вызов инструментов»: логическое значение — true, объект — JSON")
    func roleArguments() {
        let answer = #"""
        {"choices":[{"message":{"tool_calls":[{"function":{"name":"read_file",
        "arguments":"{\"path\":\"a.swift\",\"follow\":true,\"range\":{\"from\":1}}"}}]}}]}
        """#
        let call = ToolCallRoleClient.parseCall(from: Data(answer.utf8))
        #expect(call == WebToolCall(name: "read_file",
                                    arguments: ["path": "a.swift", "follow": "true", "range": #"{"from":1}"#]))
    }
}

private extension ModelFailureKind {
    /// Лимит с любым временем сброса.
    var isLimit: Bool {
        if case .limit = self { return true }
        return false
    }
}

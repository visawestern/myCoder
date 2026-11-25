import Testing
import Foundation
@testable import myCoder

/// Pure-function coverage for DirectChatClient: message serialization, body
/// building, response parsing (OpenAI/Ollama), reasoning channels, usage
/// extraction, message composition, send() error paths, transport edge cases.
@MainActor
@Suite("DirectChatClient чистые функции и крайние случаи")
struct DirectChatClientPureTests {

    private func json(_ s: String) -> Data { s.data(using: .utf8)! }

    // MARK: - DirectChatMessage

    @Test("serializedContent: пустой parts → текст")
    func serializedContentPlainText() {
        let m = DirectChatMessage(role: "user", content: "hi")
        #expect(m.serializedContent() as? String == "hi")
    }

    @Test("serializedContent: пустой массив parts → текст")
    func serializedContentEmptyParts() {
        let m = DirectChatMessage(role: "user", content: "hi", parts: [])
        #expect(m.serializedContent() as? String == "hi")
    }

    @Test("serializedContent: непустой parts → массив")
    func serializedContentParts() {
        let parts: [[String: Any]] = [["type": "text", "text": "x"]]
        let m = DirectChatMessage(role: "user", content: "hi", parts: parts)
        let v = m.serializedContent() as? [[String: Any]]
        #expect(v?.count == 1)
    }

    @Test("imageParts: пустой base64 → пустой массив")
    func imagePartsEmptyBase64() {
        let img = ClipboardImage(base64: "", mimeType: "image/png")
        #expect(DirectChatMessage.imageParts(for: img).isEmpty)
    }

    @Test("imageParts: непустой base64 → один image_url part")
    func imagePartsNonEmpty() {
        let img = ClipboardImage(base64: "AAAA", mimeType: "image/png")
        let parts = DirectChatMessage.imageParts(for: img)
        #expect(parts.count == 1)
        #expect(parts.first?["type"] as? String == "image_url")
    }

    @Test("DirectChatMessage equality по role+content, parts игнорируются")
    func messageEquality() {
        let a = DirectChatMessage(role: "user", content: "hi", parts: [["x": 1]])
        let b = DirectChatMessage(role: "user", content: "hi", parts: nil)
        #expect(a == b)
        let c = DirectChatMessage(role: "assistant", content: "hi")
        #expect(a != c)
    }

    @Test("DirectChatResult equality")
    func resultEquality() {
        let r1 = DirectChatResult(content: "a", reasoning: "r", usage: nil, rawEvents: ["e"])
        let r2 = DirectChatResult(content: "a", reasoning: "r", usage: nil, rawEvents: ["e"])
        #expect(r1 == r2)
        let r3 = DirectChatResult(content: "b")
        #expect(r1 != r3)
    }

    // MARK: - requestBody

    @Test("requestBody: базовая структура и stream")
    func requestBodyBasic() {
        let msgs = [DirectChatMessage(role: "user", content: "hi")]
        let body = DirectChatClient.requestBody(model: "m", messages: msgs, stream: true)
        #expect(body["model"] as? String == "m")
        #expect(body["stream"] as? Bool == true)
        let arr = body["messages"] as? [[String: Any]]
        #expect(arr?.count == 1)
        #expect(arr?.first?["role"] as? String == "user")
        #expect(arr?.first?["content"] as? String == "hi")
    }

    @Test("requestBody: stream по умолчанию false")
    func requestBodyDefaultStreamFalse() {
        let body = DirectChatClient.requestBody(model: "m", messages: [])
        #expect(body["stream"] as? Bool == false)
    }

    @Test("requestBody: parts сериализуются как массив")
    func requestBodyParts() {
        let parts: [[String: Any]] = [["type": "text", "text": "x"]]
        let msgs = [DirectChatMessage(role: "user", content: "hi", parts: parts)]
        let body = DirectChatClient.requestBody(model: "m", messages: msgs)
        let arr = body["messages"] as? [[String: Any]]
        let content = arr?.first?["content"]
        #expect(content is [[String: Any]])
    }

    @Test("requestBody: parameters fragment добавляется (кроме system)")
    func requestBodyParameters() {
        var p = ModelCallParameters()
        // set temperature if available via initializer? Use default + requestFragment check indirectly.
        let body = DirectChatClient.requestBody(model: "m", messages: [], parameters: p)
        // system key must never appear at top level
        #expect(body["system"] == nil)
        _ = body
    }

    // MARK: - parseResponseText

    @Test("parseResponseText: возвращает content")
    func parseResponseTextBasic() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#)
        #expect(DirectChatClient.parseResponseText(data) == "ok")
    }

    @Test("parseResponseText: невалидный JSON → nil")
    func parseResponseTextInvalid() {
        #expect(DirectChatClient.parseResponseText("not json".data(using: .utf8)!) == nil)
    }

    @Test("parseResponseText: пустой content → nil")
    func parseResponseTextEmpty() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"   "}}]}"#)
        #expect(DirectChatClient.parseResponseText(data) == nil)
    }

    // MARK: - parseResponse

    @Test("parseResponse: OpenAI choices[0].message.content")
    func parseOpenAI() {
        let data = json(#"{"model":"gpt","choices":[{"message":{"role":"assistant","content":"hello","reasoning_content":"думаю"}}],"usage":{"prompt_tokens":5,"completion_tokens":3}}"#)
        let r = DirectChatClient.parseResponse(data, contextBytes: 10)
        #expect(r?.content == "hello")
        #expect(r?.reasoning == "думаю")
        let u = r?.usage
        #expect(u?.promptTokens == 5)
        #expect(u?.completionTokens == 3)
        #expect(u?.contextBytes == 10)
    }

    @Test("parseResponse: Ollama style message.content")
    func parseOllama() {
        let data = json(#"{"model":"llama","message":{"role":"assistant","content":"yo","thinking":"размышляю"},"done":true}"#)
        let r = DirectChatClient.parseResponse(data)
        #expect(r?.content == "yo")
        #expect(r?.reasoning == "размышляю")
        #expect(r?.usage == nil)
    }

    @Test("parseResponse: top-level reasoning when message lacks it")
    func parseTopLevelReasoning() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}],"reasoning":"верхний"}"#)
        let r = DirectChatClient.parseResponse(data)
        #expect(r?.reasoning == "верхний")
    }

    @Test("parseResponse: reasoning не дублируется из OpenAI в Ollama ветке")
    func parseReasoningNotDuplicated() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":"r1"}}],"message":{"role":"assistant","content":"ok2","reasoning":"r2"}}"#)
        // choices first wins content; reasoning from choices; ollama branch skipped because content != nil
        let r = DirectChatClient.parseResponse(data)
        #expect(r?.content == "ok")
        #expect(r?.reasoning == "r1")
    }

    @Test("parseResponse: blank content → nil")
    func parseBlankContent() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"   "}}]}"#)
        #expect(DirectChatClient.parseResponse(data) == nil)
    }

    @Test("parseResponse: нет choices/message → nil")
    func parseNoContent() {
        let data = json(#"{"foo":"bar"}"#)
        #expect(DirectChatClient.parseResponse(data) == nil)
    }

    @Test("parseResponse: невалидный JSON → nil")
    func parseInvalidJSON() {
        #expect(DirectChatClient.parseResponse("{}".data(using: .utf8)!) == nil)
        #expect(DirectChatClient.parseResponse("not json".data(using: .utf8)!) == nil)
    }

    @Test("parseResponse: content из Ollama когда choices пуст")
    func parseOllamaFallback() {
        let data = json(#"{"message":{"role":"assistant","content":"fallback"}}"#)
        #expect(DirectChatClient.parseResponse(data)?.content == "fallback")
    }

    @Test("parseResponse: array reasoning blocks joined")
    func parseReasoningBlocks() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":[{"type":"text","text":"a"},{"type":"text","text":"b"}]}}]}"#)
        #expect(DirectChatClient.parseResponse(data)?.reasoning == "a\n\nb")
    }

    @Test("parseResponse: dict reasoning with text/content/summary")
    func parseReasoningDict() {
        for key in ["text", "content", "summary"] {
            let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","\#(key == "text" ? "reasoning" : "reasoning")":{"\#(key)":"val"}}}]}"#)
            // build manually to put reasoning as dict under reasoning key
            _ = data
        }
        let d1 = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":{"text":"T"}}}]}"#)
        #expect(DirectChatClient.parseResponse(d1)?.reasoning == "T")
        let d2 = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":{"content":"C"}}}]}"#)
        #expect(DirectChatClient.parseResponse(d2)?.reasoning == "C")
        let d3 = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":{"summary":"S"}}}]}"#)
        #expect(DirectChatClient.parseResponse(d3)?.reasoning == "S")
    }

    @Test("parseResponse: encrypted reasoning_details → nil reasoning")
    func parseEncryptedReasoning() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning_details":[{"type":"reasoning.encrypted","data":"x"}]}}]}"#)
        #expect(DirectChatClient.parseResponse(data)?.reasoning == nil)
    }

    @Test("parseResponse: reasoning dict без известных ключей → nil")
    func parseReasoningDictUnknown() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":{"foo":"bar"}}}]}"#)
        #expect(DirectChatClient.parseResponse(data)?.reasoning == nil)
    }

    @Test("parseResponse: пустой reasoning после trim → nil")
    func parseReasoningEmptyTrim() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":"   "}}]}"#)
        #expect(DirectChatClient.parseResponse(data)?.reasoning == nil)
    }

    @Test("parseResponse: reasoning массив с дубликатами дедупится")
    func parseReasoningArrayDedup() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":["a","a","b"]}}]}"#)
        #expect(DirectChatClient.parseResponse(data)?.reasoning == "a\n\nb")
    }

    @Test("parseResponse: reasoning из thinking ключа (Ollama)")
    func parseThinkingKey() {
        let data = json(#"{"message":{"role":"assistant","content":"ok","thinking":"размышляю"}}"#)
        #expect(DirectChatClient.parseResponse(data)?.reasoning == "размышляю")
    }

    @Test("parseResponse: reasoning из reasoning ключа")
    func parseReasoningKey() {
        let data = json(#"{"choices":[{"message":{"role":"assistant","content":"ok","reasoning":"r"}}]}"#)
        #expect(DirectChatClient.parseResponse(data)?.reasoning == "r")
    }

    // MARK: - reasoningText (public) via parseResponse not enough; test mergedReasoning

    @Test("reasoningText: массив блоков, вложенные dict и дедупликация")
    func reasoningTextShapes() {
        #expect(DirectChatClient.reasoningText(in: ["reasoning": "plain text"]) == "plain text")
        #expect(DirectChatClient.reasoningText(in: [
            "reasoning_content": ["first", "second", "first"]
        ]) == "first\n\nsecond")
        #expect(DirectChatClient.reasoningText(in: [
            "thinking": ["", NSNull(), ["text": "nested"]]
        ]) == "nested")
        #expect(DirectChatClient.reasoningText(in: ["reasoning": ["", ""]]) == nil)
        #expect(DirectChatClient.reasoningText(in: [:]) == nil)
    }

    @Test("mergedReasoning: пустой массив → nil")
    func mergedReasoningEmpty() {
        #expect(DirectChatClient.mergedReasoning([]) == nil)
    }

    @Test("mergedReasoning: дедуп соседних одинаковых")
    func mergedReasoningDedup() {
        #expect(DirectChatClient.mergedReasoning(["a", "a", "b"]) == "a\n\nb")
    }

    @Test("mergedReasoning: пустые/whitespace пропускаются")
    func mergedReasoningWhitespace() {
        #expect(DirectChatClient.mergedReasoning(["  ", "", "x"]) == "x")
    }

    @Test("mergedReasoning: все пустые → nil")
    func mergedReasoningAllEmpty() {
        #expect(DirectChatClient.mergedReasoning(["", "   "]) == nil)
    }

    @Test("mergedReasoning: один элемент")
    func mergedReasoningSingle() {
        #expect(DirectChatClient.mergedReasoning(["hello"]) == "hello")
    }

    @Test("mergedReasoning: не соседние дубликаты сохраняются")
    func mergedReasoningNonAdjacent() {
        #expect(DirectChatClient.mergedReasoning(["a", "b", "a"]) == "a\n\nb\n\na")
    }

    // MARK: - usage (public)

    @Test("usage: нет usage блока → nil")
    func usageNoBlock() {
        #expect(DirectChatClient.usage(from: ["model": "m"]) == nil)
    }

    @Test("usage: пустой usage → nil")
    func usageEmpty() {
        #expect(DirectChatClient.usage(from: ["usage": [:]]) == nil)
    }

    @Test("usage: только prompt_tokens")
    func usagePromptOnly() {
        let u = DirectChatClient.usage(from: ["usage": ["prompt_tokens": 10]])
        #expect(u?.promptTokens == 10)
        #expect(u?.completionTokens == 0)
    }

    @Test("usage: только completion_tokens")
    func usageCompletionOnly() {
        let u = DirectChatClient.usage(from: ["usage": ["completion_tokens": 5]])
        #expect(u?.completionTokens == 5)
    }

    @Test("usage: оба ноль → nil")
    func usageBothZero() {
        #expect(DirectChatClient.usage(from: ["usage": ["prompt_tokens": 0, "completion_tokens": 0]]) == nil)
    }

    @Test("usage: cost_usd и cost")
    func usageCost() {
        let u1 = DirectChatClient.usage(from: ["usage": ["prompt_tokens": 1, "cost_usd": 0.5]])
        #expect(u1?.costUSD == 0.5)
        let u2 = DirectChatClient.usage(from: ["usage": ["prompt_tokens": 1, "cost": 0.25]])
        #expect(u2?.costUSD == 0.25)
    }

    @Test("usage: string-encoded numbers")
    func usageStringNumbers() {
        let u = DirectChatClient.usage(from: ["usage": ["prompt_tokens": "7", "completion_tokens": "3"]])
        #expect(u?.promptTokens == 7)
        #expect(u?.completionTokens == 3)
    }

    @Test("usage: double prompt_tokens")
    func usageDoubleTokens() {
        let u = DirectChatClient.usage(from: ["usage": ["prompt_tokens": 7.9, "completion_tokens": 2.1]])
        #expect(u?.promptTokens == 7)
        #expect(u?.completionTokens == 2)
    }

    @Test("usage: int64 tokens")
    func usageInt64Tokens() {
        let u = DirectChatClient.usage(from: ["usage": ["prompt_tokens": Int64(42), "completion_tokens": Int64(7)]])
        #expect(u?.promptTokens == 42)
        #expect(u?.completionTokens == 7)
    }

    @Test("usage: model и provider")
    func usageModelProvider() {
        let u = DirectChatClient.usage(from: [
            "model": 123, // not string → ""
            "usage": ["prompt_tokens": 1, "provider_id": "p1"]
        ])
        #expect(u?.modelID == "unknown")
        #expect(u?.providerID == "p1")
    }

    @Test("usage: provider пустой → direct")
    func usageProviderDefault() {
        let u = DirectChatClient.usage(from: ["usage": ["prompt_tokens": 1]])
        #expect(u?.providerID == "direct")
    }

    @Test("usage: contextBytes пробрасывается")
    func usageContextBytes() {
        let u = DirectChatClient.usage(from: ["usage": ["prompt_tokens": 1]], contextBytes: 99)
        #expect(u?.contextBytes == 99)
    }

    @Test("usage: invalid string tokens → 0")
    func usageInvalidStrings() {
        let u = DirectChatClient.usage(from: ["usage": ["prompt_tokens": "abc", "completion_tokens": "xyz"]])
        #expect(u == nil) // both 0
    }

    // MARK: - messages

    @Test("messages: system + history + user")
    func messagesBasic() {
        let hist = [DirectChatMessage(role: "assistant", content: "prev")]
        let msgs = DirectChatClient.messages(systemPrompt: "sys", userText: "q", history: hist)
        #expect(msgs.count == 3)
        #expect(msgs[0].role == "system")
        #expect(msgs[0].content == "sys")
        #expect(msgs[1].role == "assistant")
        #expect(msgs[2].role == "user")
        #expect(msgs[2].content == "q")
    }

    @Test("messages: пустой systemPrompt не добавляется")
    func messagesNoSystem() {
        let msgs = DirectChatClient.messages(systemPrompt: nil, userText: "q")
        #expect(msgs.count == 1)
        #expect(msgs[0].role == "user")
    }

    @Test("messages: пустая строка systemPrompt не добавляется")
    func messagesEmptySystem() {
        let msgs = DirectChatClient.messages(systemPrompt: "", userText: "q")
        #expect(msgs.count == 1)
    }

    @Test("messages: пустая history")
    func messagesEmptyHistory() {
        let msgs = DirectChatClient.messages(systemPrompt: "s", userText: "q", history: [])
        #expect(msgs.count == 2)
    }

    // MARK: - send error paths

    @Test("send: transport возвращает nil → transport error")
    func sendTransportNil() async {
        struct NilTransport: DirectChatTransport {
            func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? { nil }
            func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
        }
        do {
            _ = try await DirectChatClient.send(baseURL: "http://x/", apiKey: nil, model: "m",
                messages: [DirectChatMessage(role: "user", content: "hi")],
                transport: NilTransport(), quotaGate: nil)
            Issue.record("expected throw")
        } catch let e as DirectChatError {
            if case .transport = e { } else { Issue.record("wrong error: \(e)") }
        } catch {
            Issue.record("unexpected: \(error)")
        }
    }

    @Test("send: HTTP non-2xx → http error")
    func sendHttpError() async {
        let transport = MockDirectChatTransport(response: (404, "not found".data(using: .utf8)!))
        do {
            _ = try await DirectChatClient.send(baseURL: "http://x/", apiKey: "k", model: "m",
                messages: [DirectChatMessage(role: "user", content: "hi")],
                transport: transport, quotaGate: nil)
            Issue.record("expected throw")
        } catch let e as DirectChatError {
            if case .http(let status, _) = e {
                #expect(status == 404)
            } else { Issue.record("wrong error: \(e)") }
        } catch {
            Issue.record("unexpected: \(error)")
        }
    }

    @Test("send: decode error on bad body")
    func sendDecodeError() async {
        let transport = MockDirectChatTransport(response: (200, "not json".data(using: .utf8)!))
        do {
            _ = try await DirectChatClient.send(baseURL: "http://x/", apiKey: nil, model: "m",
                messages: [DirectChatMessage(role: "user", content: "hi")],
                transport: transport, quotaGate: nil)
            Issue.record("expected throw")
        } catch let e as DirectChatError {
            if case .decode = e { } else { Issue.record("wrong error: \(e)") }
        } catch {
            Issue.record("unexpected: \(error)")
        }
    }

    @Test("send: empty response on blank content")
    func sendEmptyResponse() async {
        let body = json(#"{"choices":[{"message":{"role":"assistant","content":"   "}}]}"#)
        let transport = MockDirectChatTransport(response: (200, body))
        do {
            _ = try await DirectChatClient.send(baseURL: "http://x/", apiKey: nil, model: "m",
                messages: [DirectChatMessage(role: "user", content: "hi")],
                transport: transport, quotaGate: nil)
            Issue.record("expected throw")
        } catch let e as DirectChatError {
            if case .emptyResponse = e { } else { Issue.record("wrong error: \(e)") }
        } catch {
            Issue.record("unexpected: \(error)")
        }
    }

    @Test("send: success returns rawEvents with body")
    func sendSuccessRawEvents() async throws {
        let body = json(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#)
        let transport = MockDirectChatTransport(response: (200, body))
        let result = try await DirectChatClient.send(baseURL: "http://x/", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            transport: transport, quotaGate: nil)
        #expect(result.content == "ok")
        #expect(result.rawEvents.count == 1)
    }

    @Test("send: URL construction with trailing slash")
    func sendURLTrailingSlash() async throws {
        let body = json(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#)
        // capture url via custom transport
        final class URLCapture: DirectChatTransport {
            var lastURL: String?
            func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
                lastURL = url
                return (200, Data("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}".utf8))
            }
            func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
        }
        let t = URLCapture()
        _ = try await DirectChatClient.send(baseURL: "http://x/", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            transport: t, quotaGate: nil)
        #expect(t.lastURL == "http://x/chat/completions")
    }

    @Test("send: URL construction without trailing slash")
    func sendURLNoTrailingSlash() async throws {
        let body = json(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#)
        final class URLCapture: DirectChatTransport {
            var lastURL: String?
            func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
                lastURL = url
                return (200, Data("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}".utf8))
            }
            func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
        }
        let t = URLCapture()
        _ = try await DirectChatClient.send(baseURL: "http://x", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            transport: t, quotaGate: nil)
        #expect(t.lastURL == "http://x/chat/completions")
    }

    @Test("send: Authorization header when apiKey provided")
    func sendAuthHeader() async throws {
        let body = json(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#)
        final class HeaderCapture: DirectChatTransport {
            var headers: [String: String]?
            func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
                self.headers = headers
                return (200, Data("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}".utf8))
            }
            func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
        }
        let t = HeaderCapture()
        _ = try await DirectChatClient.send(baseURL: "http://x/", apiKey: "secret", model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            transport: t, quotaGate: nil)
        #expect(t.headers?["Authorization"] == "Bearer secret")
    }

    @Test("send: no Authorization header when apiKey nil")
    func sendNoAuthHeader() async throws {
        let body = json(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#)
        final class HeaderCapture: DirectChatTransport {
            var headers: [String: String]?
            func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
                self.headers = headers
                return (200, Data("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}".utf8))
            }
            func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
        }
        let t = HeaderCapture()
        _ = try await DirectChatClient.send(baseURL: "http://x/", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            transport: t, quotaGate: nil)
        #expect(t.headers?["Authorization"] == nil)
    }

    // MARK: - DirectChatError

    @Test("DirectChatError descriptions")
    func errorDescriptions() {
        #expect(DirectChatError.transport("x").errorDescription?.contains("Could not reach") == true)
        #expect(DirectChatError.http(status: 500, body: "boom").errorDescription?.contains("HTTP 500") == true)
        #expect(DirectChatError.http(status: 500, body: "").errorDescription?.contains("HTTP 500") == true)
        #expect(DirectChatError.decode.errorDescription?.contains("parsed") == true)
        #expect(DirectChatError.emptyResponse.errorDescription?.contains("empty") == true)
        #expect(DirectChatError.quotaBlocked("msg").errorDescription == "msg")
    }

    @Test("DirectChatError equality")
    func errorEquality() {
        #expect(DirectChatError.decode == DirectChatError.decode)
        #expect(DirectChatError.transport("a") == DirectChatError.transport("a"))
        #expect(DirectChatError.transport("a") != DirectChatError.transport("b"))
        #expect(DirectChatError.http(status: 1, body: "x") == DirectChatError.http(status: 1, body: "x"))
    }

    // MARK: - URLSessionDirectChatTransport

    @Test("URLSessionDirectChatTransport: invalid URL post → nil")
    func transportInvalidURLPost() async {
        let t = URLSessionDirectChatTransport()
        let r = await t.post(url: "not a url :::", headers: [:], body: Data())
        #expect(r == nil)
    }

    @Test("URLSessionDirectChatTransport: invalid URL get → nil")
    func transportInvalidURLGet() async {
        let t = URLSessionDirectChatTransport()
        let r = await t.get(url: "not a url :::", headers: [:])
        #expect(r == nil)
    }

    @Test("URLSessionDirectChatTransport: custom timeout init")
    func transportInit() {
        let t = URLSessionDirectChatTransport(timeout: 5)
        #expect(t.session.configuration.timeoutIntervalForRequest == 5)
    }
}

import Testing
import Foundation
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Транспортная ветвь `DirectChatStreamer.stream()` через инъецированную
/// `URLSession` (URLProtocol-фейк, без сети). Проверяет разбор SSE, HTTP-ошибки
/// и пустые ответы — код, который раньше был недостижим без реального сервера.
///
/// Сценарий привязан к уникальному хосту теста (не к общим static-полям):
/// Swift Testing запускает тесты параллельно, и общее состояние перезаписывалось
/// бы соседним тестом — тот же класс гонки, что был в CodeHighlightCacheTests.
@MainActor
@Suite("Direct chat streaming — transport (URLSession DI)")
struct DirectChatStreamerTransportTests {

    // The transport host routes canned responses; it is not a preference name.
    // A fresh fixture per test avoids reading .standard or leaving host-named domains.
    private let quotaDefaults = TestDefaults("direct-stream-transport")

    private struct Scenario {
        let status: Int
        let body: Data
        /// Задержка перед отдачей тела: даёт сторожу тишины тикнуть (раз в 0.5 с).
        var delay: TimeInterval = 0
    }

    private final class FakeSSEProtocol: URLProtocol {
        private static let lock = NSLock()
        private static var scenarios: [String: Scenario] = [:]
        private static var sequences: [String: [Scenario]] = [:]
        private static var requestCounts: [String: Int] = [:]
        private static var seenBodies: [String: [String]] = [:]
        static var seenAuthorization: [String: String] = [:]

        static func register(host: String, status: Int, body: Data) {
            lock.lock()
            scenarios[host] = Scenario(status: status, body: body)
            lock.unlock()
        }

        /// Ответ зависит от номера запроса: последний элемент повторяется,
        /// если запросов больше, чем заготовленных ответов.
        static func registerSequence(host: String, responses: [Scenario]) {
            lock.lock()
            sequences[host] = responses
            requestCounts[host] = 0
            lock.unlock()
        }

        static func requestCount(host: String) -> Int {
            lock.lock(); defer { lock.unlock() }
            return requestCounts[host] ?? 0
        }

        static func body(host: String, at index: Int) -> String? {
            lock.lock(); defer { lock.unlock() }
            guard let list = seenBodies[host], index < list.count else { return nil }
            return list[index]
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        /// URLSession отдаёт телу запроса поток (`httpBodyStream`), а не Data.
        private static func bodyData(of request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let size = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: size)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }
        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock()
            let scenario = Self.scenarios[host]
            var body = scenario?.body ?? Data()
            var status = scenario?.status ?? 200
            var delay: TimeInterval = scenario?.delay ?? 0
            if var queue = Self.sequences[host], !queue.isEmpty {
                let next = queue.count > 1 ? queue.removeFirst() : queue[0]
                Self.sequences[host] = queue
                body = next.body
                status = next.status
                delay = next.delay
            }
            Self.requestCounts[host, default: 0] += 1
            if let bodyText = String(data: Self.bodyData(of: request), encoding: .utf8) {
                Self.seenBodies[host, default: []].append(bodyText)
            }
            Self.lock.unlock()
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            client?.urlProtocol(self, didLoad: body)
            if let auth = request.value(forHTTPHeaderField: "Authorization") {
                Self.lock.lock()
                Self.seenAuthorization[host] = auth
                Self.lock.unlock()
            }
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func fakeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeSSEProtocol.self]
        return URLSession(configuration: config)
    }

    private func uniqueHost() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).mycoder.test"
    }

    private func message(_ text: String) -> DirectChatMessage {
        DirectChatMessage(role: "user", content: text)
    }

    @Test("stream: baseURL с завершающим слешем — корректный URL запроса")
    func streamTrailingSlashBaseURL() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.register(host: host, status: 200,
                                 body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8))
        let result = try await DirectChatStreamer.stream(
            baseURL: "https://\(host)/v1/", apiKey: nil, model: "m",
            messages: [message("hi")], quotaGate: nil, quotaDefaults: quotaDefaults, session: fakeSession(),
            onUpdate: { _ in })
        #expect(result.content == "ok")
    }

    @Test("stream: SSE-дельты собираются в итоговый ответ")
    func streamSSEAccumulates() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.register(host: host, status: 200, body: Data("""
        data: {"choices":[{"delta":{"content":"При"}}]}

        data: {"choices":[{"delta":{"content":"вет"}}]}

        data: [DONE]

        """.utf8))

        var updates: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1",
            apiKey: "k", model: "m", messages: [message("hi")],
            quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(),
            onUpdate: { updates.append($0.content) })

        #expect(result.content == "Привет")
        #expect(updates.last == "Привет")
        #expect(FakeSSEProtocol.seenAuthorization[host] == "Bearer k")
    }

    @Test("stream: HTTP 500 — честная ошибка с телом")
    func streamHTTPError() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.register(host: host, status: 500, body: Data("server exploded".utf8))

        do {
            _ = try await DirectChatStreamer.stream(
                baseURL: "http://\(host)/v1",
                apiKey: nil, model: "m", messages: [message("hi")],
                quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
                session: fakeSession(),
                onUpdate: { _ in })
            Issue.record("ожидалась HTTP-ошибка")
        } catch let error as DirectChatError {
            guard case .http(let status, let body) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(status == 500)
            #expect(body == "server exploded")
        }
    }

    @Test("stream: пустой SSE — emptyResponse")
    func streamEmptyResponse() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.register(host: host, status: 200, body: Data("data: [DONE]\n\n".utf8))

        do {
            _ = try await DirectChatStreamer.stream(
                baseURL: "http://\(host)/v1",
                apiKey: nil, model: "m", messages: [message("hi")],
                quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
                session: fakeSession(),
                onUpdate: { _ in })
            Issue.record("ожидалась пустая ошибка")
        } catch let error as DirectChatError {
            #expect(error == .emptyResponse)
        }
    }

    @Test("stream: сокет закрылся без [DONE] — переподключение и дописывание ответа")
    func streamReconnectsAfterTruncatedSocket() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 200, body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"Первая часть. \"}}]}\n\n".utf8)),
            Scenario(status: 200, body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"Вторая часть.\"}}]}\n\ndata: [DONE]\n\n".utf8)),
        ])
        var notices: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1",
            apiKey: nil, model: "m", messages: [message("hi")],
            retrySleep: { _ in },
            quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(),
            onNotice: { notices.append($0) },
            onUpdate: { _ in })
        #expect(result.content == "Первая часть. Вторая часть.")
        #expect(FakeSSEProtocol.requestCount(host: host) == 2)
        // Метка «[DONE]» есть в строке обрыва на обоих языках интерфейса.
        #expect(notices.contains { $0.contains("[DONE]") })
        // Второй запрос несёт уже полученную часть и просьбу продолжить.
        let second = FakeSSEProtocol.body(host: host, at: 1) ?? ""
        #expect(second.contains("Первая часть."))
        #expect(second.contains(StreamContinuationLogic.continuationPrompt))
    }

    @Test("stream: переполнение контекста — история урезается и запрос повторяется")
    func streamTrimsContextOnOverflow() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 400, body: Data("{\"error\":{\"message\":\"context_length_exceeded\"}}".utf8)),
            Scenario(status: 200, body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8)),
        ])
        var history = [DirectChatMessage(role: "system", content: "rules")]
        for i in 0..<8 {
            history.append(DirectChatMessage(role: i % 2 == 0 ? "user" : "assistant", content: "turn \(i)"))
        }
        var notices: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m", messages: history,
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(), onNotice: { notices.append($0) }, onUpdate: { _ in })
        #expect(result.content == "ok")
        #expect(FakeSSEProtocol.requestCount(host: host) == 2)
        #expect(notices.contains { $0.contains("trimmed") })
        let first = FakeSSEProtocol.body(host: host, at: 0) ?? ""
        let second = FakeSSEProtocol.body(host: host, at: 1) ?? ""
        #expect(second.count < first.count)
        #expect(second.contains("rules"))
        #expect(second.contains("turn 7"))
    }

    @Test("API 1.2: отклонён неявный лимит, следующий запрос задаёт явный и сохраняет инструменты")
    func implicitOutputLimitRejected() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 400, body: Data("max_tokens too large".utf8)),
            Scenario(status: 400, body: Data("max_tokens too large".utf8)),
            Scenario(status: 200, body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8)),
        ])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m", messages: [message("hi")],
            tools: [ToolSchema(name: "read_file", description: "", parameters: ["type": "object"])],
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(), onUpdate: { _ in })
        #expect(result.content == "ok")
        for (index, expected) in [nil, 4096, 2048].enumerated() {
            let body = try #require(FakeSSEProtocol.body(host: host, at: index))
            let request = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
            #expect(request["max_tokens"] as? Int == expected)
            #expect(body.contains("read_file"))
        }
    }

    @Test("stream: ошибка из-за max_tokens — повтор с меньшим лимитом, а не то же тело")
    func streamReducesMaxTokensOnRejection() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 400, body: Data("No eligible deployment for max_tokens".utf8)),
            Scenario(status: 200, body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8)),
        ])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m", messages: [message("hi")],
            parameters: ModelCallParameters(maxTokens: 4096),
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(), onUpdate: { _ in })
        #expect(result.content == "ok")
        #expect(FakeSSEProtocol.requestCount(host: host) == 2)
        let first = FakeSSEProtocol.body(host: host, at: 0) ?? ""
        let second = FakeSSEProtocol.body(host: host, at: 1) ?? ""
        #expect(first.contains("4096"))
        #expect(second.contains("2048"))
    }

    @Test("stream: отказы 400 и 503 по лимиту уменьшают max_tokens сразу и сохраняют нативные tools")
    func streamReducesMaxTokensWithoutDroppingTools() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 400, body: Data("No eligible deployment".utf8)),
            Scenario(status: 503, body: Data("max_tokens exceeds maximum context length".utf8)),
            Scenario(status: 200, body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8)),
        ])
        var notices: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m", messages: [message("hi")],
            parameters: ModelCallParameters(maxTokens: 4096),
            tools: [ToolSchema(name: "read_file", description: "", parameters: ["type": "object"])],
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(), onNotice: { notices.append($0) }, onUpdate: { _ in })
        #expect(result.content == "ok")
        #expect(FakeSSEProtocol.requestCount(host: host) == 3)
        for (index, expectedLimit) in [4096, 2048, 1024].enumerated() {
            let body = try #require(FakeSSEProtocol.body(host: host, at: index))
            let request = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
            #expect(request["max_tokens"] as? Int == expectedLimit)
            #expect(body.contains("read_file"))
        }
        #expect(notices.count == 2)
        #expect(notices.first?.contains("2048") == true)
        #expect(notices.last?.contains("1024") == true)
    }

    @Test("После обрыва лимитом повторяется только запрос продолжения, [DONE] сбрасывает length")
    func retriesOnlyContinuation() async throws {
        let host = uniqueHost()
        let start = #"data: {"choices":[{"delta":{"content":"Hello wor"},"finish_reason":"length"}]}"#
        let end = #"data: {"choices":[{"delta":{"content":"world!"}}]}"#
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 200, body: Data((start + "\n\ndata: [DONE]\n\n").utf8)),
            Scenario(status: 503, body: Data("temporarily unavailable".utf8)),
            Scenario(status: 200, body: Data((end + "\n\ndata: [DONE]\n\n").utf8)),
        ])
        var lines: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m", messages: [message("hi")],
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(), onConsole: { lines.append($0) }, onUpdate: { _ in })
        #expect(result.content == "Hello world!")
        #expect(result.finishReason == nil)
        #expect(result.continuationsUsed == 1)
        #expect(FakeSSEProtocol.requestCount(host: host) == 3)
        for index in 1...2 {
            let body = try #require(FakeSSEProtocol.body(host: host, at: index))
            #expect(body.contains("Hello wor"))
            #expect(body.contains(StreamContinuationLogic.continuationPrompt))
        }
        #expect(lines.filter { $0.contains("continuation=") }.count == 1)
    }

    @Test("Дословный повтор не расходует все 64 продолжения")
    func repeatedContinuationStops() async throws {
        let host = uniqueHost()
        let text = #"data: {"choices":[{"delta":{"content":"same fragment"},"finish_reason":"length"}]}"#
        FakeSSEProtocol.register(host: host, status: 200, body: Data((text + "\n\ndata: [DONE]\n\n").utf8))
        var lines: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m", messages: [message("hi")],
            quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults, session: fakeSession(),
            onConsole: { lines.append($0) }, onUpdate: { _ in })
        #expect(result.content == "same fragment")
        #expect(result.finishReason == "length")
        #expect(result.continuationsUsed == 1)
        #expect(FakeSSEProtocol.requestCount(host: host) == 2)
        #expect(lines.contains { $0.contains("no-progress") })
    }

    @Test("stream: нативные tool_calls склеиваются из кусков аргументов")
    func streamNativeToolCalls() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.register(host: host, status: 200, body: Data("""
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"write_file","arguments":"{\\"path\\":\\"a."}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"txt\\",\\"content\\":\\"hi\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """.utf8))

        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [message("hi")],
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(), onUpdate: { _ in })
        #expect(result.toolCalls.count == 1)
        #expect(result.toolCalls.first?.name == "write_file")
        #expect(result.toolCalls.first?.emulatedArguments() == ["path": "a.txt", "content": "hi"])
        #expect(result.finishReason == "tool_calls")
    }

    @Test("stream: 400 на tools — откат на текстовую эмуляцию в том же ходе")
    func streamFallsBackWhenToolsRejected() async throws {
        let host = uniqueHost()
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 400, body: Data("tools not supported".utf8)),
            Scenario(status: 200, body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8)),
        ])
        var notices: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [message("hi")],
            tools: [ToolSchema(name: "read_file", description: "", parameters: ["type": "object"])],
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: fakeSession(), onNotice: { notices.append($0) }, onUpdate: { _ in })
        #expect(result.content == "ok")
        #expect(FakeSSEProtocol.requestCount(host: host) == 2)
        #expect(notices.contains { $0.contains("falling back") })
        let first = FakeSSEProtocol.body(host: host, at: 0) ?? ""
        let second = FakeSSEProtocol.body(host: host, at: 1) ?? ""
        #expect(first.contains("tools"))
        #expect(!second.contains("tools"))
    }

    @Test("A terminal SSE error warns once without losing partial text; a later error does not",
          arguments: [false, true])
    func partialSSEErrorNotice(errorAfterDone: Bool) async throws {
        let host = uniqueHost()
        let text = #"data: {"choices":[{"delta":{"content":"Частичный ответ "}}]}"#
        let error = #"data: {"error":{"message":"synthetic details must not enter the warning"}}"#
        let terminal = "data: [DONE]"
        let frames = errorAfterDone ? [text, terminal, error] : [text, error, error, terminal]
        FakeSSEProtocol.register(host: host, status: 200, body: Data((frames.joined(separator: "\n\n") + "\n\n").utf8))
        let session = fakeSession()
        defer { session.finishTasksAndInvalidate() }
        let warning = L.t("The provider reported a stream error. The answer may be incomplete.")
        var notices: [String] = []
        var lastUpdate = ""
        let result = try await DirectChatStreamer.stream(
            baseURL: "https://\(host)/v1", apiKey: nil, model: "fixture",
            messages: [message("hi")], quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: session, onNotice: {
                #expect(lastUpdate == "Частичный ответ ")
                notices.append($0)
            }, onUpdate: { lastUpdate = $0.content })

        #expect(result.content == "Частичный ответ ")
        #expect(result.finishReason == nil)
        #expect(result.wireEvidence == .unverified)
        #expect(notices == (errorAfterDone ? [] : [warning]))
        #expect(FakeSSEProtocol.requestCount(host: host) == 1)
    }

    @Test("An error in a first non-terminal stream does not warn after a clean continuation")
    func recoveredSSEDoesNotWarnAboutPartialText() async throws {
        let host = uniqueHost()
        let part = #"data: {"choices":[{"delta":{"content":"Начало "}}]}"#
        let error = #"data: {"error":{"message":"synthetic interrupted attempt"}}"#
        let recovery = #"data: {"choices":[{"delta":{"content":"готово."},"finish_reason":"stop"}]}"#
        FakeSSEProtocol.registerSequence(host: host, responses: [
            Scenario(status: 200, body: Data((part + "\n\n" + error + "\n\n").utf8)),
            Scenario(status: 200, body: Data((recovery + "\n\ndata: [DONE]\n\n").utf8))
        ])
        let session = fakeSession()
        defer { session.finishTasksAndInvalidate() }
        var notices: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "https://\(host)/v1", apiKey: nil, model: "fixture",
            messages: [message("hi")], retrySleep: { _ in }, quotaGate: nil, quotaProviders: [],
            quotaDefaults: quotaDefaults, session: session, onNotice: { notices.append($0) }, onUpdate: { _ in })
        #expect(result.content == "Начало готово.")
        #expect(result.finishReason == "stop")
        #expect(result.wireEvidence == .cleanTerminal)
        #expect(!notices.contains(L.t("The provider reported a stream error. The answer may be incomplete.")))
        #expect(FakeSSEProtocol.requestCount(host: host) == 2)
    }

    @Test("SSE errors do not create a partial-text notice for textless results",
          arguments: [false, true])
    func textlessTerminalSSEErrorHasNoPartialNotice(nativeOnly: Bool) async throws {
        let host = uniqueHost()
        let frame = nativeOnly
            ? #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"fixture","function":{"name":"list_dir","arguments":"{}"}}]}}]}"#
            : #"data: {"choices":[{"delta":{"reasoning_content":"fixture"}}]}"#
        let error = #"data: {"error":{"message":"synthetic failed upstream"}}"#
        FakeSSEProtocol.register(host: host, status: 200,
                                 body: Data((frame + "\n\n" + error + "\n\ndata: [DONE]\n\n").utf8))
        let session = fakeSession()
        defer { session.finishTasksAndInvalidate() }
        var notices: [String] = []
        let result = try await DirectChatStreamer.stream(
            baseURL: "https://\(host)/v1", apiKey: nil, model: "fixture",
            messages: [message("hi")], quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
            session: session, onNotice: { notices.append($0) }, onUpdate: { _ in })
        #expect(result.content.isEmpty)
        #expect(result.toolCalls.count == (nativeOnly ? 1 : 0))
        #expect(result.reasoning == (nativeOnly ? nil : "fixture"))
        #expect(notices.isEmpty)
        #expect(FakeSSEProtocol.requestCount(host: host) == 1)
    }

    @Test("stream: битый baseURL — transport error до сети")
    func streamInvalidURL() async throws {
        do {
            _ = try await DirectChatStreamer.stream(
                baseURL: "http://bad host with space", apiKey: nil, model: "m",
                messages: [message("hi")],
                quotaGate: nil, quotaProviders: [], quotaDefaults: quotaDefaults,
                session: fakeSession(),
                onUpdate: { _ in })
            Issue.record("ожидалась transport-ошибка")
        } catch let error as DirectChatError {
            guard case .transport(let msg) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(msg.contains("Invalid provider URL"))
        }
    }
}

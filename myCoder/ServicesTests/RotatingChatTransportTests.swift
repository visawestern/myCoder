import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 2.2/3.1: транспорт ротации в Services проверяется без UI.
@Suite("Транспорт ротации (книга 2.2/3.1)")
struct RotatingChatTransportTests {

    private final class FakeProvider: URLProtocol {
        private static let lock = NSLock()
        private static var sequences: [String: [(status: Int, body: Data)]] = [:]
        private static var counts: [String: Int] = [:]

        static func register(host: String, responses: [(status: Int, body: Data)]) {
            lock.lock()
            sequences[host] = responses
            counts[host] = 0
            lock.unlock()
        }

        static func count(host: String) -> Int {
            lock.lock(); defer { lock.unlock() }
            return counts[host] ?? 0
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock()
            let responses = Self.sequences[host] ?? [(200, Data())]
            let index = Self.counts[host] ?? 0
            Self.counts[host] = index + 1
            Self.lock.unlock()
            let response = responses[min(index, responses.count - 1)]
            let http = HTTPURLResponse(url: request.url!, statusCode: response.status,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: response.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProvider.self]
        return URLSession(configuration: config)
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).mycoder.test"
    }

    private func sse(_ text: String, finish: String = "stop") -> Data {
        Data("""
        data: {"choices":[{"delta":{"content":"\(text)"}}]}

        data: {"choices":[{"delta":{},"finish_reason":"\(finish)"}]}

        data: [DONE]

        """.utf8)
    }

    private func collect(_ stream: AsyncThrowingStream<TransportEvent, Error>) async throws -> [TransportEvent] {
        var events: [TransportEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    @Test("Одна модель: текст, финал и сырые события доходят")
    func singleTargetStreamsText() async throws {
        let host = host()
        FakeProvider.register(host: host, responses: [(200, sse("ok"))])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")))
        #expect(events.contains(.text("ok")))
        #expect(events.contains(.finish(reason: "stop")))
        #expect(events.contains { if case .rawEvents = $0 { return true }; return false })
    }

    @Test("Reasoning отдаётся дельтой при накопительных обновлениях")
    func reasoningIsDelta() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"reasoning_content":"дум"}}]}

        data: {"choices":[{"delta":{"reasoning_content":"думаю"}}]}

        data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        let reasoning = events.compactMap { event -> String? in
            if case .reasoning(let chunk) = event { return chunk }
            return nil
        }
        #expect(reasoning == ["дум", "думаю"],
                "reasoning_content приходит дельтой, а транспорт отдаёт приращение накопительного текста")
    }

    @Test("Обрыв по лимиту: текстовый блок вызова не отдаётся")
    func cutByLimitYieldsNoTextCalls() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"content":"```tool\\n{\\"name\\": \\"write_file\\""},"finish_reason":"length"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        #expect(events.contains(.finish(reason: "length")))
        #expect(!events.contains { if case .toolCall = $0 { return true }; return false },
                "обрезанный блок нельзя исполнять")
    }

    @Test("Нативные tool_calls результата доходят событием")
    func nativeToolCallsArrive() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"read_file","arguments":"{\\"path\\":\\"a.swift\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        #expect(events.contains {
            if case .toolCall(let call) = $0 { return call.name == "read_file" }
            return false
        })
    }

    @Test("Usage провайдера доходит событием")
    func usageArrives() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"content":"ok"}}]}

        data: {"choices":[],"usage":{"prompt_tokens":5,"completion_tokens":2,"total_tokens":7}}

        data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        #expect(events.contains { if case .usage = $0 { return true }; return false })
    }

    @Test("Лимит первой модели: переключение на вторую со служебной строкой")
    func rotationSwitchesOnLimit() async throws {
        let first = host()
        let second = host()
        FakeProvider.register(host: first, responses: [(429, Data("rate limit".utf8))])
        FakeProvider.register(host: second, responses: [(200, sse("second answer"))])
        let transport = RotatingChatTransport(targets: [
            RotationTarget(providerID: "p1", baseURL: "http://\(first)/v1", apiKey: nil, model: "model-one"),
            RotationTarget(providerID: "p2", baseURL: "http://\(second)/v1", apiKey: nil, model: "model-two"),
        ], session: session())
        let events = try await collect(transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "hi")], model: "model-one")))
        #expect(events.contains(.text("second answer")))
        #expect(events.contains {
            if case .notice(let text) = $0 {
                return text.contains("model-one") && text.contains("model-two")
            }
            return false
        })
    }

    @Test("SSE-откат: completion с текстовым вызовом даёт toolCall и строку в консоль")
    func fallbackKeepsToolCalls() async throws {
        let host = host()
        let completion = """
        {"choices":[{"message":{"role":"assistant","content":"```tool\\n{\\"name\\": \\"read_file\\", \\"args\\": {\\"path\\": \\"a.swift\\"}}\\n```"}}]}
        """
        FakeProvider.register(host: host, responses: [
            (400, Data("stream not supported".utf8)),
            (200, Data(completion.utf8)),
        ])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session(),
            fallbackTransport: URLSessionDirectChatTransport(session: session()))
        let events = try await collect(transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")))
        #expect(events.contains {
            if case .toolCall(let call) = $0 { return call.name == "read_file" }
            return false
        }, "вызов из completion-отката обязан дойти до движка")
        #expect(events.contains {
            if case .console(let line) = $0 { return line.contains("completion fallback") }
            return false
        })
    }
}

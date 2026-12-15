import Testing
import Foundation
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

    private struct Scenario {
        let status: Int
        let body: Data
    }

    private final class FakeSSEProtocol: URLProtocol {
        private static let lock = NSLock()
        private static var scenarios: [String: Scenario] = [:]
        static var seenAuthorization: [String: String] = [:]

        static func register(host: String, status: Int, body: Data) {
            lock.lock()
            scenarios[host] = Scenario(status: status, body: body)
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock()
            let scenario = Self.scenarios[host]
            Self.lock.unlock()
            let response = HTTPURLResponse(
                url: request.url!, statusCode: scenario?.status ?? 200,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: scenario?.body ?? Data())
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
            messages: [message("hi")], session: fakeSession(),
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
            quotaGate: nil, quotaProviders: [],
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
                quotaGate: nil, quotaProviders: [],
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
                quotaGate: nil, quotaProviders: [],
                session: fakeSession(),
                onUpdate: { _ in })
            Issue.record("ожидалась пустая ошибка")
        } catch let error as DirectChatError {
            #expect(error == .emptyResponse)
        }
    }

    @Test("stream: битый baseURL — transport error до сети")
    func streamInvalidURL() async throws {
        do {
            _ = try await DirectChatStreamer.stream(
                baseURL: "http://bad host with space", apiKey: nil, model: "m",
                messages: [message("hi")],
                quotaGate: nil, quotaProviders: [],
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

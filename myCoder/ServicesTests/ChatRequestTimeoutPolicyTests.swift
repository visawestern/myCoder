import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Медленная модель может не отдавать ни байта 5–20 минут. Наш код не должен
/// обрывать такой запрос: соединение закрывает только сервер (owner directive
/// 2026-12-03). Эти тесты фиксируют политику на уровне чистых констант и
/// реальных URLSession-конфигураций, а не комментариев.
@Suite("Медленные запросы ждут сервер, а не наш таймаут")
struct ChatRequestTimeoutPolicyTests {

    @Test("Общая политика — практически бесконечное ожидание")
    func policyIsEffectivelyInfinite() {
        #expect(ChatNetworkTimeouts.noTimeout >= 60 * 60 * 24 * 365)
    }

    @Test("DirectChatStreamer по умолчанию не обрывает медленную модель")
    func streamerDefaultIsNoTimeout() {
        #expect(DirectChatStreamer.defaultTimeout == ChatNetworkTimeouts.noTimeout)
    }

    @Test("URLSessionDirectChatTransport по умолчанию не обрывает запрос")
    func transportDefaultIsNoTimeout() {
        let transport = URLSessionDirectChatTransport()
        #expect(transport.session.configuration.timeoutIntervalForRequest
            == ChatNetworkTimeouts.noTimeout)
        #expect(transport.session.configuration.timeoutIntervalForResource
            == ChatNetworkTimeouts.noTimeout)
    }

    @Test("У серверного хода нет 90-секундного предохранителя")
    func serveTurnHasNo90SecondCutoff() throws {
        let loop = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+ToolLoop.swift")
        #expect(!loop.contains("90_000_000_000"))
        #expect(!loop.contains("startServeTimeout"))
        let send = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+DirectSend.swift")
        #expect(!send.contains("startServeTimeout"))
    }

    @Test("Прямая сводка использует долгие таймауты ожидания данных и всего запроса")
    func directSummaryUsesConfiguredTimeouts() async throws {
        let timeout = ConversationCompactionLogic.summaryRequestTimeout
        #expect(timeout == ChatNetworkTimeouts.noTimeout)
        let defaults = TestDefaults("summary-timeouts")
        defer { defaults.removeDomain() }

        // An unsupported scheme cannot reach a socket, even if interception
        // breaks. The loopback host also keeps this out of model proxy rotation.
        let summarize = ConversationSummarizer.openAICompatibleTransport(
            baseURL: "mycoder-summary-fixture://127.0.0.1/v1", apiKey: nil, model: "fixture",
            quotaGate: nil, quotaDefaults: defaults, prepareTransport: { transport in
                let configuration = transport.session.configuration
                #expect(configuration.timeoutIntervalForRequest == timeout)
                #expect(configuration.timeoutIntervalForResource == timeout)
                configuration.protocolClasses = [SummaryFixtureProtocol.self]
                return URLSessionDirectChatTransport(session: URLSession(configuration: configuration))
            }
        )
        #expect(try await summarize(SummaryFixtureProtocol.prompt) == SummaryFixtureProtocol.answer)
    }

    @Test("Без перехватчика неподдерживаемая схема завершается ошибкой транспорта")
    func defaultSummaryDoesNotRetryUnsupportedScheme() async throws {
        let defaults = TestDefaults("summary-unsupported-scheme")
        defer { defaults.removeDomain() }
        let summarize = ConversationSummarizer.openAICompatibleTransport(
            baseURL: "mycoder-summary-fixture://127.0.0.1/v1", apiKey: nil, model: "fixture",
            quotaGate: nil, quotaDefaults: defaults
        )
        do {
            _ = try await summarize(SummaryFixtureProtocol.prompt)
            Issue.record("Неподдерживаемая схема не может вернуть сводку без перехватчика")
        } catch DirectChatError.transport {
            // Никакой другой адрес или провайдер не должен подхватывать запрос.
        }
    }

    private final class SummaryFixtureProtocol: URLProtocol {
        static let prompt = "Сведи важные решения. Keep exactly this prompt."
        static let answer = "Проверочная сводка"

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.scheme == "mycoder-summary-fixture"
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            do {
                let input = try JSONValue.decode(body())
                let expected: JSONValue = [
                    "model": "fixture", "stream": false,
                    "messages": [["role": "user", "content": .string(Self.prompt)]]
                ]
                guard let url = request.url, url.path == "/v1/chat/completions",
                      request.httpMethod == "POST", input == expected,
                      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                     headerFields: ["Content-Type": "application/json"]) else {
                    throw URLError(.cannotParseResponse)
                }
                let result: JSONValue = ["choices": [["message": ["role": "assistant", "content": .string(Self.answer)]]]]
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: try result.encoded())
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}

        private func body() throws -> Data {
            if let data = request.httpBody { return data }
            guard let stream = request.httpBodyStream else { throw URLError(.cannotDecodeContentData) }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&chunk, maxLength: chunk.count)
                if count < 0 { throw URLError(.cannotDecodeContentData) }
                if count == 0 { return data }
                data.append(contentsOf: chunk.prefix(count))
            }
        }
    }
}

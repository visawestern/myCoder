import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Непокрытые ветви `MimoServeClient` через инъецированную `URLSession`
/// (URLProtocol-фейк, без сети). Уникальный хост на сценарий — parallel
/// suite'ы не перезаписывают состояние. Покрываем sendMessage-форматы,
/// replyToQuestion, getMessages, updateGlobalConfig, syncStart-фолбэк и
/// ConnectionFailure/409.
@Suite("MimoServeClient — непокрытые ветви")
struct MimoServeClientBranchTests {

    private struct Scenario {
        let status: Int
        let body: Data
    }

    private final class FakeProtocol: URLProtocol {
        private static let lock = NSLock()
        private static var scenarios: [String: Scenario] = [:]

        static func register(host: String, status: Int, body: Data) {
            lock.lock(); scenarios[host] = Scenario(status: status, body: body); lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".serve.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock(); let scenario = Self.scenarios[host]; Self.lock.unlock()
            let response = HTTPURLResponse(
                url: request.url!, statusCode: scenario?.status ?? 200,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: scenario?.body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProtocol.self]
        return URLSession(configuration: config)
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).serve.test"
    }

    private func client(_ h: String) -> MimoServeClient {
        MimoServeClient(host: h, port: 8765, session: session())
    }

    private let msgJSON = #"{"info":{"role":"assistant","id":"m1"},"parts":[{"type":"text","text":"hi"}]}"#

    // MARK: - sendMessage response formats

    private func send(_ h: String) async throws -> [MimoMessageResponse] {
        try await client(h).sendMessage(
            sessionID: "s1",
            parts: [.text("hello")],
            options: MessageSendOptions(agent: "build", modelID: nil, providerID: nil,
                                        variant: nil, messageID: nil, permission: nil)
        )
    }

    @Test("MiMo request diagnostics record only byte count, never URL, session or body")
    func sendLogsOnlyByteCount() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data(msgJSON.utf8))
        let parts: [MessageContentPart] = [.text("fixture private prompt Пример 🐱")]
        let options = MessageSendOptions(agent: "build", modelID: "fixture-model", providerID: "fixture-provider")
        let expectedBytes = try options.requestBody(parts: parts).encoded().count
        let trace = SendableBox<[String]>([])
        let warnings = SendableBox<[String]>([])

        let messages = try await AppLog.$failureSink.withValue({ entry in warnings.mutate { $0.append(entry) } }) {
            try await client(h).sendMessage(
                sessionID: "fixture-session-no-log", parts: parts, options: options,
                recordRequestTrace: { entry in trace.mutate { $0.append(entry) } }
            )
        }

        #expect(messages.first?.textContent == "hi")
        #expect(trace.value == ["[MiMo REQ] POST bodyBytes=\(expectedBytes)"])
        #expect(warnings.value.isEmpty)
    }

    @Test("Unrecognized MiMo response logs its byte count, not its body", arguments: [
        "Пример 🐱 synthetic-response-value",
        #"{"parts":"unexpected","note":"synthetic-response-value with \u2699 and slash\/"}"#,
        String(repeating: "a", count: 285) + "synthetic-response-value",
    ])
    func sendUnrecognizedResponseLogsOnlyByteCount(_ body: String) async throws {
        let h = host()
        let data = Data(body.utf8)
        FakeProtocol.register(host: h, status: 200, body: data)
        let warnings = SendableBox<[String]>([])

        let messages = try await AppLog.$failureSink.withValue({ entry in warnings.mutate { $0.append(entry) } }) {
            try await client(h).sendMessage(
                sessionID: "fixture-session", parts: [.text("fixture prompt")],
                options: MessageSendOptions(agent: "build"),
                recordRequestTrace: { _ in }
            )
        }

        #expect(messages.isEmpty)
        #expect(warnings.value == ["⚠️ Decode MiMo response (\(data.count) bytes) failed: emptyResponse"])
    }

    @Test("sendMessage: ответ true → пустой массив")
    func sendTrueResponse() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data("true".utf8))
        #expect(try await send(h).isEmpty)
    }

    @Test("sendMessage: одиночное сообщение → массив из одного")
    func sendSingleMessage() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data(msgJSON.utf8))
        let messages = try await send(h)
        #expect(messages.count == 1)
        #expect(messages[0].info?.id == "m1")
    }

    @Test("sendMessage: массив сообщений → все сообщения")
    func sendMessageArray() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data("[\(msgJSON),\(msgJSON)]".utf8))
        #expect(try await send(h).count == 2)
    }

    @Test("sendMessage: обёртка messages → распаковка")
    func sendWrappedMessages() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data("{\"messages\":[\(msgJSON)]}".utf8))
        #expect(try await send(h).count == 1)
    }

    @Test("sendMessage: обёртка message → распаковка")
    func sendWrappedMessage() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data("{\"message\":\(msgJSON)}".utf8))
        #expect(try await send(h).count == 1)
    }

    @Test("sendMessage: обёртка text → синтетическое сообщение")
    func sendWrappedText() async throws {
        let h = host()
        // Ветка object["text"] — fallback для совместимых serve с ДРУГОЙ формой
        // ответа. Голый {"text":...} декодируется как пустая MimoMessageResponse
        // (все поля optional), поэтому добавляем несовместимый тип `parts`:
        // оба decode падают, и управление доходит до честной ветви "text".
        let body = #"{"text":"ответ","parts":"unexpected-shape"}"#
        FakeProtocol.register(host: h, status: 200, body: Data(body.utf8))
        let messages = try await send(h)
        #expect(messages.count == 1)
        #expect(messages[0].info?.role == "assistant")
        #expect(messages[0].textContent == "ответ")
    }

    @Test("sendMessage: 409 → sessionBusy, 500 → httpError с сообщением")
    func sendErrorBranches() async {
        let busy = host()
        FakeProtocol.register(host: busy, status: 409, body: Data())
        do {
            _ = try await send(busy)
            Issue.record("ожидалась sessionBusy")
        } catch let error as MimoServeError {
            guard case .sessionBusy = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
        } catch { Issue.record("неверный тип: \(error)") }

        let failed = host()
        FakeProtocol.register(host: failed, status: 500,
                              body: Data(#"{"error":[{"message":"boom","note":"detail"}]}"#.utf8))
        do {
            _ = try await send(failed)
            Issue.record("ожидалась httpError")
        } catch let error as MimoServeError {
            guard case .httpError(let code, let message) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 500)
            #expect(message == "boom (detail)")
        } catch { Issue.record("неверный тип: \(error)") }
    }

    // MARK: - syncStart / getMessages / reply / config

    @Test("syncStart(message): true → фолбэк-сессия с заголовком сообщения")
    func syncStartTrueFallback() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data("true".utf8))
        let session = try await client(h).syncStart(message: "hello")
        #expect(session.title == "hello")
        #expect(!session.id.isEmpty)
    }

    @Test("syncStart(message:files): true → фолбэк-сессия")
    func syncStartWithFilesFallback() async throws {
        let h = host()
        FakeProtocol.register(host: h, status: 200, body: Data("true".utf8))
        let session = try await client(h).syncStart(message: "hello", files: ["a.swift"])
        #expect(session.title == "hello")
    }

    @Test("getMessages: успех и HTTP-ошибка")
    func getMessagesBranches() async throws {
        let ok = host()
        FakeProtocol.register(host: ok, status: 200, body: Data("[\(msgJSON)]".utf8))
        let messages = try await client(ok).getMessages(sessionID: "s1", limit: 5)
        #expect(messages.count == 1)

        let bad = host()
        FakeProtocol.register(host: bad, status: 503, body: Data())
        do {
            _ = try await client(bad).getMessages(sessionID: "s1")
            Issue.record("ожидалась httpError")
        } catch let error as MimoServeError {
            guard case .httpError(let code, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 503)
        }
    }

    @Test("replyToQuestion: HTTP-ошибка → httpError")
    func replyHTTPError() async {
        let h = host()
        FakeProtocol.register(host: h, status: 400, body: Data("bad".utf8))
        do {
            try await client(h).replyToQuestion(requestID: "r1", answers: [["a"]])
            Issue.record("ожидалась httpError")
        } catch let error as MimoServeError {
            guard case .httpError(let code, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 400)
        } catch { Issue.record("неверный тип: \(error)") }
    }

    @Test("updateGlobalConfig: HTTP-ошибка → httpError")
    func updateConfigHTTPError() async {
        let h = host()
        FakeProtocol.register(host: h, status: 403, body: Data())
        do {
            _ = try await client(h).updateGlobalConfig(["key": "value"])
            Issue.record("ожидалась httpError")
        } catch let error as MimoServeError {
            guard case .httpError(let code, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 403)
        } catch { Issue.record("неверный тип: \(error)") }
    }
}

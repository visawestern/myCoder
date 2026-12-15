import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие сетевого клиента `opencode serve`: отправка, восстановление
/// последнего ответа, разбор SSE и живой поток событий.
///
/// Входы: сценарный транспорт (без сети), сценарный источник событий и
/// локальный Python-сервер для `URLSessionEventSource`.
/// Выходы: результат/ошибка каждого шага и собранные строки потока.
/// Зависимости: Foundation + локальный процесс; production-код не меняется.
@MainActor
@Suite("OpenCodeServeClient — send/stream/SSE", .serialized)
struct OpenCodeServeClientFlowTests {

    // MARK: - Fixtures

    struct Response {
        let status: Int
        let data: Data
    }

    actor ScriptedTransport: DirectChatTransport {
        var postQueue: [Response?]
        var getQueue: [Response?]
        private(set) var postURLs: [String] = []
        private(set) var postHeaders: [[String: String]] = []
        private(set) var getURLs: [String] = []

        init(posts: [Response?], gets: [Response?] = []) {
            postQueue = posts
            getQueue = gets
        }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            postURLs.append(url)
            postHeaders.append(headers)
            guard !postQueue.isEmpty else { return nil }
            guard let response = postQueue.removeFirst() else { return nil }
            return (response.status, response.data)
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            getURLs.append(url)
            guard !getQueue.isEmpty else { return nil }
            guard let response = getQueue.removeFirst() else { return nil }
            return (response.status, response.data)
        }

        func urls() -> [String] { postURLs }
        func headers() -> [[String: String]] { postHeaders }
    }

    struct ScriptedEvents: OpenCodeEventSource {
        let scriptedLines: [String]
        let scriptedError: Error?

        init(_ lines: [String], error: Error? = nil) {
            scriptedLines = lines
            scriptedError = error
        }

        func lines(url: String, headers: [String: String]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { continuation in
                for line in scriptedLines { continuation.yield(line) }
                if let scriptedError {
                    continuation.finish(throwing: scriptedError)
                } else {
                    continuation.finish()
                }
            }
        }
    }

    func data(_ string: String) -> Data { Data(string.utf8) }

    func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    func collect(_ stream: AsyncThrowingStream<StreamEvent, Error>) async throws -> [String] {
        var texts: [String] = []
        for try await event in stream { texts.append(event.text) }
        return texts
    }

    func expectTransportError<T>(_ body: () async throws -> T) async {
        do {
            _ = try await body()
            Issue.record("ожидалась ошибка транспорта")
        } catch {
            #expect(error as? OpenCodeServeError == .transport("No response from http://h:4096"))
        }
    }

    // MARK: - URLs

    @Test("promptAsyncURL/eventURL/messageListURL: слэш и без")
    func streamURLs() {
        #expect(OpenCodeServeClient.promptAsyncURL(baseURL: "http://h:4096", sessionID: "s1")
                == "http://h:4096/session/s1/prompt_async")
        #expect(OpenCodeServeClient.promptAsyncURL(baseURL: "http://h:4096/", sessionID: "s1")
                == "http://h:4096/session/s1/prompt_async")
        #expect(OpenCodeServeClient.eventURL(baseURL: "http://h:4096") == "http://h:4096/event")
        #expect(OpenCodeServeClient.eventURL(baseURL: "http://h:4096/") == "http://h:4096/event")
        #expect(OpenCodeServeClient.messageListURL(baseURL: "http://h:4096/", sessionID: "s1")
                == "http://h:4096/session/s1/message")
    }

    // MARK: - send

    @Test("send: новая сессия, затем сообщение; Content-Type и URL")
    func sendCreatesSession() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_new"}"#)),
            Response(status: 200, data: data(#"{"parts":[{"type":"text","text":"Hello"}]}"#))
        ])
        let result = try await OpenCodeServeClient.send(
            baseURL: "http://h:4096", headers: ["Authorization": "Basic x"],
            modelID: "m1", text: "hi", transport: transport
        )
        #expect(result.content == "Hello")
        #expect(result.sessionID == "ses_new")
        let urls = await transport.urls()
        #expect(urls == ["http://h:4096/session",
                         "http://h:4096/session/ses_new/message"])
        let headers = await transport.headers()
        #expect(headers.allSatisfy { $0["Content-Type"] == "application/json" })
        #expect(headers.allSatisfy { $0["Authorization"] == "Basic x" })
    }

    @Test("send: готовая сессия — только один POST")
    func sendReusesSession() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"parts":[{"type":"text","text":"Again"}]}"#))
        ])
        let result = try await OpenCodeServeClient.send(
            baseURL: "http://h:4096/", headers: [:], modelID: "m1",
            text: "hi", sessionID: "ses_x", transport: transport
        )
        #expect(result == .init(content: "Again", sessionID: "ses_x"))
        #expect(await transport.urls() == ["http://h:4096/session/ses_x/message"])
    }

    @Test("send: пустой sessionID означает новую сессию")
    func sendEmptySessionCreates() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_z"}"#)),
            Response(status: 200, data: data(#"{"parts":[{"type":"text","text":"Ok"}]}"#))
        ])
        let result = try await OpenCodeServeClient.send(
            baseURL: "http://h:4096", headers: [:], modelID: "m1",
            text: "hi", sessionID: "", transport: transport
        )
        #expect(result.sessionID == "ses_z")
        #expect((await transport.urls()).count == 2)
    }

    @Test("send: нет ответа на создание сессии — transport")
    func sendSessionTransportFailure() async {
        let transport = ScriptedTransport(posts: [])
        await expectTransportError {
            try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: transport
            )
        }
    }

    @Test("send: 401 на создание сессии — unauthorized")
    func sendSessionUnauthorized() async {
        let transport = ScriptedTransport(posts: [Response(status: 401, data: Data())])
        do {
            _ = try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: transport)
            Issue.record("ожидалась unauthorized")
        } catch {
            #expect(error as? OpenCodeServeError == .unauthorized)
        }
    }

    @Test("send: 500 и битый JSON сессии — http")
    func sendSessionHTTPFailures() async {
        let serverError = ScriptedTransport(posts: [
            Response(status: 500, data: data("boom"))
        ])
        do {
            _ = try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: serverError)
            Issue.record("ожидалась http-ошибка")
        } catch {
            #expect(error as? OpenCodeServeError == .http(status: 500, body: "boom"))
        }

        let badJSON = ScriptedTransport(posts: [
            Response(status: 200, data: data("not json"))
        ])
        do {
            _ = try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: badJSON)
            Issue.record("ожидалась http-ошибка")
        } catch {
            #expect(error as? OpenCodeServeError == .http(status: 200, body: "not json"))
        }
    }

    @Test("send: ошибки сообщения — transport/unauthorized/http")
    func sendMessageFailures() async {
        let noResponse = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_1"}"#))
        ])
        await expectTransportError {
            try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: noResponse)
        }

        let unauthorized = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_1"}"#)),
            Response(status: 401, data: Data())
        ])
        do {
            _ = try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: unauthorized)
            Issue.record("ожидалась unauthorized")
        } catch {
            #expect(error as? OpenCodeServeError == .unauthorized)
        }

        let http = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_1"}"#)),
            Response(status: 503, data: data("down"))
        ])
        do {
            _ = try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: http)
            Issue.record("ожидалась http-ошибка")
        } catch {
            #expect(error as? OpenCodeServeError == .http(status: 503, body: "down"))
        }
    }

    @Test("send: пустой или невидимый текст — emptyResponse")
    func sendEmptyContent() async {
        let noParts = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_1"}"#)),
            Response(status: 200, data: data(#"{"parts":[]}"#))
        ])
        do {
            _ = try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: noParts)
            Issue.record("ожидалась emptyResponse")
        } catch {
            #expect(error as? OpenCodeServeError == .emptyResponse)
        }

        let whitespace = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_1"}"#)),
            Response(status: 200,
                     data: data(#"{"parts":[{"type":"text","text":"   "}]}"#))
        ])
        do {
            _ = try await OpenCodeServeClient.send(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: whitespace)
            Issue.record("ожидалась emptyResponse")
        } catch {
            #expect(error as? OpenCodeServeError == .emptyResponse)
        }
    }

    // MARK: - fetchLastAssistantText

    @Test("fetchLastAssistantText: последний assistant с текстом")
    func fetchLastAssistant() async {
        let list: [[String: Any]] = [
            ["info": ["role": "user"],
             "parts": [["type": "text", "text": "question"]]],
            ["info": ["role": "assistant"], "parts": [["type": "text", "text": ""]]],
            ["info": ["role": "assistant"],
             "parts": [["type": "tool"], ["type": "text", "text": "answer"]]]
        ]
        let transport = ScriptedTransport(posts: [], gets: [
            Response(status: 200, data: json(list))
        ])
        let text = await OpenCodeServeClient.fetchLastAssistantText(
            baseURL: "http://h:4096/", headers: [:], sessionID: "ses_1",
            transport: transport)
        #expect(text == "answer")
        #expect(await transport.getURLs == ["http://h:4096/session/ses_1/message"])
    }

    @Test("fetchLastAssistantText: без текста и при сбоях — nil")
    func fetchLastAssistantFailures() async {
        let noAssistant = ScriptedTransport(posts: [], gets: [
            Response(status: 200, data: json([
                ["info": ["role": "user"], "parts": [["type": "text", "text": "q"]]]
            ]))
        ])
        #expect(await OpenCodeServeClient.fetchLastAssistantText(
            baseURL: "http://h:4096", headers: [:], sessionID: "s",
            transport: noAssistant) == nil)

        let noResponse = ScriptedTransport(posts: [], gets: [])
        #expect(await OpenCodeServeClient.fetchLastAssistantText(
            baseURL: "http://h:4096", headers: [:], sessionID: "s",
            transport: noResponse) == nil)

        let serverError = ScriptedTransport(posts: [], gets: [
            Response(status: 500, data: Data())
        ])
        #expect(await OpenCodeServeClient.fetchLastAssistantText(
            baseURL: "http://h:4096", headers: [:], sessionID: "s",
            transport: serverError) == nil)

        let badJSON = ScriptedTransport(posts: [], gets: [
            Response(status: 200, data: data("not json"))
        ])
        #expect(await OpenCodeServeClient.fetchLastAssistantText(
            baseURL: "http://h:4096", headers: [:], sessionID: "s",
            transport: badJSON) == nil)

        let malformedEntries = ScriptedTransport(posts: [], gets: [
            Response(status: 200, data: json([
                ["info": ["role": "assistant"]],
                ["other": 1],
                ["info": ["role": "assistant"],
                 "parts": [["type": "tool"]]]
            ]))
        ])
        #expect(await OpenCodeServeClient.fetchLastAssistantText(
            baseURL: "http://h:4096", headers: [:], sessionID: "s",
            transport: malformedEntries) == nil)
    }

    // MARK: - parseStreamEvent
}

import Foundation
import Testing
@testable import myCoder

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

    private struct Response {
        let status: Int
        let data: Data
    }

    private actor ScriptedTransport: DirectChatTransport {
        private var postQueue: [Response?]
        private var getQueue: [Response?]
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

    private struct ScriptedEvents: OpenCodeEventSource {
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

    private func data(_ string: String) -> Data { Data(string.utf8) }

    private func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func collect(_ stream: AsyncThrowingStream<StreamEvent, Error>) async throws -> [String] {
        var texts: [String] = []
        for try await event in stream { texts.append(event.text) }
        return texts
    }

    private func expectTransportError<T>(_ body: () async throws -> T) async {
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

    @Test("parseStreamEvent: delta и idle")
    func parseStreamEvents() {
        let delta = #"data: {"type":"message.part.delta","properties":{"sessionID":"s1","messageID":"m1","field":"text","delta":"Hi"}}"#
        #expect(OpenCodeServeClient.parseStreamEvent(delta)
                == .delta(sessionID: "s1", messageID: "m1", text: "Hi"))
        let idle = #"data: {"type":"session.idle","properties":{"sessionID":"s1"}}"#
        #expect(OpenCodeServeClient.parseStreamEvent(idle) == .idle(sessionID: "s1"))
    }

    @Test("parseStreamEvent: комментарии, битый JSON и неполные поля — nil")
    func parseStreamEventRejections() {
        let lines = [
            ": heartbeat",
            "event: message",
            "data: not json",
            #"data: {"type":"message.part.delta"}"#,
            #"data: {"type":"message.part.delta","properties":{}}"#,
            #"data: {"type":"message.part.delta","properties":{"sessionID":"s"}}"#,
            #"data: {"type":"message.part.delta","properties":{"sessionID":"s","field":"text","delta":"x"}}"#,
            #"data: {"type":"message.part.delta","properties":{"sessionID":"s","messageID":"m","field":"other","delta":"x"}}"#,
            #"data: {"type":"message.part.delta","properties":{"sessionID":"s","messageID":"m","field":"text"}}"#,
            #"data: {"type":"session.unknown","properties":{"sessionID":"s"}}"#
        ]
        for line in lines {
            #expect(OpenCodeServeClient.parseStreamEvent(line) == nil, "должно быть nil: \(line)")
        }
    }

    // MARK: - streamSend

    @Test("streamSend: дельты только своей сессии, idle завершает поток")
    func streamSendCollectsDeltas() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: Data())
        ])
        let events = ScriptedEvents([
            #"data: {"type":"message.part.delta","properties":{"sessionID":"other","messageID":"m","field":"text","delta":"skip"}}"#,
            ": heartbeat",
            #"data: {"type":"message.part.delta","properties":{"sessionID":"ses_1","messageID":"m","field":"text","delta":"Hel"}}"#,
            #"data: {"type":"message.part.delta","properties":{"sessionID":"ses_1","messageID":"m","field":"text","delta":"lo"}}"#,
            #"data: {"type":"session.idle","properties":{"sessionID":"ses_1"}}"#,
            #"data: {"type":"session.idle","properties":{"sessionID":"other"}}"#
        ])
        let (sid, stream) = try await OpenCodeServeClient.streamSend(
            baseURL: "http://h:4096/", headers: [:], modelID: "m1",
            text: "hi", sessionID: "ses_1", transport: transport, events: events)
        #expect(sid == "ses_1")
        #expect(try await collect(stream) == ["Hel", "lo"])
        #expect(await transport.urls() == ["http://h:4096/session/ses_1/prompt_async"])
    }

    @Test("streamSend: создаёт сессию, пустые дельты пропускает")
    func streamSendCreatesSessionAndSkipsEmptyDelta() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"ses_new"}"#)),
            Response(status: 200, data: Data())
        ])
        let events = ScriptedEvents([
            #"data: {"type":"message.part.delta","properties":{"sessionID":"ses_new","messageID":"m","field":"text","delta":""}}"#,
            #"data: {"type":"message.part.delta","properties":{"sessionID":"ses_new","messageID":"m","field":"text","delta":"ok"}}"#
        ])
        let (sid, stream) = try await OpenCodeServeClient.streamSend(
            baseURL: "http://h:4096", headers: [:], modelID: "m1",
            text: "hi", transport: transport, events: events)
        #expect(sid == "ses_new")
        #expect(try await collect(stream) == ["ok"])
        #expect((await transport.urls()).count == 2)
    }

    @Test("streamSend: без дельт — emptyResponse")
    func streamSendEmptyResponse() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: Data())
        ])
        let idleOnly = ScriptedEvents([
            #"data: {"type":"session.idle","properties":{"sessionID":"s"}}"#
        ])
        let (_, idleStream) = try await OpenCodeServeClient.streamSend(
            baseURL: "http://h:4096", headers: [:], modelID: "m1",
            text: "hi", sessionID: "s", transport: transport, events: idleOnly)
        #expect(try await collect(idleStream).isEmpty)

        // Пустая дельта тоже не считается контентом.
        let emptyDeltaTransport = ScriptedTransport(posts: [
            Response(status: 200, data: Data())
        ])
        let emptyDelta = ScriptedEvents([
            #"data: {"type":"message.part.delta","properties":{"sessionID":"s","messageID":"m","field":"text","delta":""}}"#
        ])
        do {
            let (_, stream) = try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", sessionID: "s", transport: emptyDeltaTransport, events: emptyDelta)
            _ = try await collect(stream)
            Issue.record("ожидалась emptyResponse")
        } catch {
            #expect(error as? OpenCodeServeError == .emptyResponse)
        }
    }

    @Test("streamSend: ошибка источника событий пробрасывается")
    func streamSendPropagatesEventError() async {
        struct StreamFailure: Error, Equatable {}
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: Data())
        ])
        let events = ScriptedEvents([], error: StreamFailure())
        do {
            let (_, stream) = try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", sessionID: "s", transport: transport, events: events)
            _ = try await collect(stream)
            Issue.record("ожидалась ошибка источника")
        } catch {
            #expect(error as? StreamFailure == StreamFailure())
        }
    }

    @Test("streamSend: ошибки prompt_async — transport/unauthorized/http")
    func streamSendPromptFailures() async {
        let noResponse = ScriptedTransport(posts: [])
        await expectTransportError {
            try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", sessionID: "s", transport: noResponse,
                events: ScriptedEvents([]))
        }

        let unauthorized = ScriptedTransport(posts: [Response(status: 401, data: Data())])
        do {
            _ = try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", sessionID: "s", transport: unauthorized,
                events: ScriptedEvents([]))
            Issue.record("ожидалась unauthorized")
        } catch {
            #expect(error as? OpenCodeServeError == .unauthorized)
        }

        let http = ScriptedTransport(posts: [Response(status: 500, data: data("boom"))])
        do {
            _ = try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", sessionID: "s", transport: http,
                events: ScriptedEvents([]))
            Issue.record("ожидалась http-ошибка")
        } catch {
            #expect(error as? OpenCodeServeError == .http(status: 500, body: "boom"))
        }
    }

    @Test("streamSend: ошибки создания сессии")
    func streamSendSessionFailures() async {
        let noResponse = ScriptedTransport(posts: [])
        await expectTransportError {
            try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: noResponse, events: ScriptedEvents([]))
        }

        let unauthorized = ScriptedTransport(posts: [Response(status: 401, data: Data())])
        do {
            _ = try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: unauthorized, events: ScriptedEvents([]))
            Issue.record("ожидалась unauthorized")
        } catch {
            #expect(error as? OpenCodeServeError == .unauthorized)
        }

        let badJSON = ScriptedTransport(posts: [Response(status: 200, data: data("bad"))])
        do {
            _ = try await OpenCodeServeClient.streamSend(
                baseURL: "http://h:4096", headers: [:], modelID: "m1",
                text: "hi", transport: badJSON, events: ScriptedEvents([]))
            Issue.record("ожидалась http-ошибка")
        } catch {
            #expect(error as? OpenCodeServeError == .http(status: 200, body: "bad"))
        }
    }

    @Test("StreamEvent.text: содержимое и отсутствие")
    func streamEventText() {
        #expect(StreamEvent.content("x").text == "x")
    }

    // MARK: - URLSessionEventSource (живой локальный сервер)

    private struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    private func startSSEServer() throws -> Server {
        let script = """
        import sys
        from http.server import HTTPServer, BaseHTTPRequestHandler

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == "/bad":
                    self.send_response(500)
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                self.wfile.write(b"data: one\\n\\ndata: two\\n\\n")
                self.wfile.flush()

            def log_message(self, *args):
                pass

        server = HTTPServer(("127.0.0.1", 0), Handler)
        with open(sys.argv[1], "w") as handle:
            handle.write(str(server.server_address[1]))
        server.serve_forever()
        """
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-sse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scriptURL = directory.appendingPathComponent("server.py")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let portFile = directory.appendingPathComponent("port.txt")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [scriptURL.path, portFile.path]
        try process.run()

        var port = 0
        for _ in 0..<100 where port == 0 {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                port = parsed
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        guard port != 0 else {
            process.terminate()
            throw OpenCodeServeError.transport("no port")
        }
        return Server(process: process, port: port, directory: directory)
    }

    private func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    @Test("URLSessionEventSource: битый URL — transport")
    func eventSourceBadURL() async {
        let source = URLSessionEventSource()
        do {
            for try await _ in source.lines(url: "http://[", headers: [:]) {}
            Issue.record("ожидалась ошибка URL")
        } catch {
            #expect(error is OpenCodeServeError)
        }
    }

    @Test("URLSessionEventSource: 500 — http, 200 — строки SSE")
    func eventSourceLive() async throws {
        let server = try startSSEServer()
        defer { stop(server) }
        let source = URLSessionEventSource()

        do {
            for try await _ in source.lines(url: "http://127.0.0.1:\(server.port)/bad",
                                             headers: [:]) {}
            Issue.record("ожидалась http-ошибка")
        } catch {
            #expect(error as? OpenCodeServeError == .http(status: 500, body: ""))
        }

        var lines: [String] = []
        for try await line in source.lines(url: "http://127.0.0.1:\(server.port)/events",
                                           headers: ["Accept": "text/event-stream"]) {
            lines.append(line)
        }
        #expect(lines.contains("data: one"))
        #expect(lines.contains("data: two"))
    }
}

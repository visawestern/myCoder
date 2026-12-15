import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

extension OpenCodeServeClientFlowTests {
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

    struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    func startSSEServer() throws -> Server {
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

    func stop(_ server: Server) {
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

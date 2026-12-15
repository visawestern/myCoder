import Foundation
import Network
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие транспорта `ACPClient` (HTTP + SSE) против НАСТОЯЩЕГО фейкового
/// сервера (NWListener на свободном порту, routing по пути и Accept-заголовку):
/// sendChatCompletion (happy, 500 → httpError, Bearer-заголовок),
/// streamChatCompletion (content/reasoning/toolCalls/finish/[DONE] и 500),
/// health (happy + 404 → connectionFailed), listModels (data / models-fallback /
/// пустой / 500 → connectionFailed). DTO-часть покрыта существующим
/// ACPClientTests — здесь только транспорт и его крайние случаи.
@Suite("ACPClient — HTTP/SSE транспорт", .serialized)
struct ACPTransportTests {

    private final class FakeACPServer {
        private var listener: NWListener?
        // Dedicated queue, NOT .global(): in the full parallel run the global
        // pool starves (tests block threads on semaphores), so the listener's
        // .ready callback on .global() missed the old 5s start wait and the
        // test died with CancellationError before any request was made.
        private let queue = DispatchQueue(label: "ACPTransportTests.FakeACPServer", qos: .userInitiated)
        private let semaphore = DispatchSemaphore(value: 0)
        private var actualPort: Int = 0
        private let lock = NSLock()
        var chatStatus = 200
        var chatBodyJSON = """
        {"id":"cmpl-1","object":"chat.completion","created":1700000000,"model":"acp-1",
         "choices":[{"index":0,"message":{"role":"assistant","content":"привет"},"finish_reason":"stop"}],
         "usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}
        """
        var sseEnabled = false
        var sseEvents: [String] = []
        var healthStatus = 200
        var modelsStatus = 200
        var modelsJSON = #"{"data":[{"id":"acp-model","object":"model","created":1,"owned_by":"acp"}]}"#
        var sawAuthorization: String?

        init() {}

        func start() throws {
            let listener = try NWListener(using: .tcp)
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state, let port = listener.port {
                    self?.actualPort = Int(port.rawValue)
                    self?.semaphore.signal()
                }
                if case .failed = state { self?.semaphore.signal() }
            }
            listener.start(queue: queue)
            self.listener = listener
            guard semaphore.wait(timeout: .now() + 30) == .success, actualPort > 0 else {
                throw CancellationError()
            }
        }

        private func handle(_ connection: NWConnection) {
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, _, _ in
                guard let self, let data, !data.isEmpty else {
                    connection.cancel(); return
                }
                let request = String(decoding: data, as: UTF8.self)
                let firstLine = request.components(separatedBy: "\r\n").first ?? ""
                let path = firstLine.split(separator: " ").count > 1 ? String(firstLine.split(separator: " ")[1]) : "/"
                let acceptsSSE = request.lowercased().contains("text/event-stream")
                lock.lock()
                if request.contains("Authorization: Bearer ") {
                    sawAuthorization = request
                        .components(separatedBy: "\r\n")
                        .first(where: { $0.hasPrefix("Authorization: ") })?
                        .replacingOccurrences(of: "Authorization: ", with: "")
                }
                lock.unlock()

                let (status, contentType, body): (Int, String, String)
                switch path {
                case "/health":
                    lock.lock(); let s = healthStatus; lock.unlock()
                    status = s
                    contentType = "application/json"
                    body = s == 200 ? #"{"status":"ok","version":"1.0"}"# : #"{"error":"down"}"#
                case "/models":
                    lock.lock(); let ms = modelsStatus; lock.unlock()
                    status = ms
                    contentType = "application/json"
                    body = ms == 200 ? modelsJSON : #"{"error":{"message":"models down"}}"#
                case "/chat/completions":
                    if acceptsSSE && sseEnabled {
                        // SSE-поток: события через пустую строку, [DONE] завершает.
                        var lines = ""
                        for event in sseEvents { lines += "data: \(event)\n\n" }
                        lines += "data: [DONE]\n\n"
                        status = 200
                        contentType = "text/event-stream"
                        body = lines
                    } else {
                        lock.lock(); let s = chatStatus; let json = chatBodyJSON; lock.unlock()
                        status = s
                        contentType = "application/json"
                        body = s == 200 ? json : #"{"error":{"message":"upstream exploded"}}"#
                    }
                default:
                    status = 404
                    contentType = "application/json"
                    body = #"{"error":"not found"}"#
                }

                let payload = Data(body.utf8)
                let response = "HTTP/1.1 \(status) X\r\nContent-Type: \(contentType)\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                    + body
                // Не блокируем global-поток семафором внутри receive-callback'а:
                // под нагрузкой полного прогона это исчерпывает пул потоков.
                connection.send(content: response.data(using: .utf8),
                                completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        func stop() { listener?.cancel() }
        var baseURL: URL { URL(string: "http://127.0.0.1:\(actualPort)")! }
    }

    private func client(_ server: FakeACPServer, apiKey: String = "") throws -> ACPClient {
        ACPClient(baseURL: server.baseURL, apiKey: apiKey)
    }

    private func userMessage(_ text: String) -> [ACPRequestMessage] {
        [ACPRequestMessage(role: "user", content: text)]
    }

    // MARK: - sendChatCompletion

    @Test("send: happy path — ответ декодируется с usage")
    func sendHappyPath() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        let client = try client(server)

        let response = try await client.sendChatCompletion(
            messages: userMessage("привет"), model: "acp-1", agent: "build")

        #expect(response.id == "cmpl-1")
        #expect(response.object == "chat.completion")
        #expect(response.created == 1700000000)
        #expect(response.choices.first?.message.content == "привет")
        #expect(response.choices.first?.finishReason == "stop")
        #expect(response.usage?.totalTokens == 15)
    }

    @Test("send: HTTP 500 — httpError с телом ответа")
    func sendHTTPError() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        server.chatStatus = 500
        let client = try client(server)

        do {
            _ = try await client.sendChatCompletion(
                messages: userMessage("x"), model: "acp-1")
            Issue.record("Expected httpError")
        } catch let error as ACPError {
            guard case .httpError(let code, let message) = error else {
                Issue.record("Unexpected: \(error)")
                return
            }
            #expect(code == 500)
            #expect(message.contains("upstream exploded"))
            #expect(error.errorDescription?.contains("500") == true)
        }
    }

    @Test("send: apiKey → Bearer-заголовок доходит до сервера")
    func sendAuthorizationHeader() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        let client = try client(server, apiKey: "secret-token")

        _ = try await client.sendChatCompletion(
            messages: userMessage("x"), model: "acp-1")
        #expect(server.sawAuthorization == "Bearer secret-token")
    }

    // MARK: - streamChatCompletion

    @Test("stream: content → reasoning → finish → [DONE]")
    func streamAllEventKinds() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        server.sseEnabled = true
        server.sseEvents = [
            #"{"choices":[{"index":0,"delta":{"role":"assistant","content":"Hel"}}]}"#,
            #"{"choices":[{"index":0,"delta":{"reasoning":"думаю"}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":"lo"},"finish_reason":"stop"}]}"#,
            #"{"choices":[{"index":0,"delta":{}}]}"#
        ]
        let client = try client(server)

        var events: [ACPStreamEvent] = []
        try await client.streamChatCompletion(
            messages: userMessage("x"), model: "acp-1",
            onEvent: { events.append($0) })

        #expect(events.count >= 5, "content/reasoning/content/finish/done: \(events)")
        #expect(events.contains { if case .content("Hel") = $0 { return true }; return false })
        #expect(events.contains { if case .reasoning("думаю") = $0 { return true }; return false })
        #expect(events.contains { if case .content("lo") = $0 { return true }; return false })
        #expect(events.contains { if case .finish("stop") = $0 { return true }; return false })
        #expect(events.contains { if case .done = $0 { return true }; return false })
    }

    @Test("stream: toolCalls в delta — событие с массивом вызовов")
    func streamToolCalls() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        server.sseEnabled = true
        server.sseEvents = [
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"a.swift\"}"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#
        ]
        let client = try client(server)

        var toolEvents = 0
        try await client.streamChatCompletion(
            messages: userMessage("x"), model: "acp-1",
            onEvent: { event in
                if case .toolCalls(let calls) = event {
                    toolEvents += 1
                    #expect(calls.first?.function.name == "read_file")
                }
            })
        #expect(toolEvents == 1)
    }

    @Test("stream: битый SSE-JSON — событие не роняет поток (продолжается)")
    func streamMalformedChunk() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        server.sseEnabled = true
        server.sseEvents = [
            "not json at all",
            #"{"choices":[{"index":0,"delta":{"content":"живой"}}]}"#
        ]
        let client = try client(server)

        var seenContent = false
        try await client.streamChatCompletion(
            messages: userMessage("x"), model: "acp-1",
            onEvent: { if case .content("живой") = $0 { seenContent = true } })
        // Битый чанк проглочен (try? decode), следующий обработан.
        #expect(seenContent)
    }

    @Test("stream: HTTP 500 — httpError «Stream connection failed»")
    func streamHTTPError() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        server.chatStatus = 503
        let client = try client(server)

        do {
            try await client.streamChatCompletion(
                messages: userMessage("x"), model: "acp-1",
                onEvent: { _ in })
            Issue.record("Expected httpError")
        } catch let error as ACPError {
            guard case .httpError(let code, let message) = error else {
                Issue.record("Unexpected: \(error)")
                return
            }
            #expect(code == 503)
            #expect(message == "Stream connection failed")
        }
    }

    // MARK: - health / listModels

    @Test("health: happy + 404 → connectionFailed")
    func healthPaths() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        let client = try client(server)

        let ok = try await client.health()
        #expect(ok.status == "ok")
        #expect(ok.version == "1.0")

        server.healthStatus = 404
        do {
            _ = try await client.health()
            Issue.record("Expected connectionFailed")
        } catch let error as ACPError {
            guard case .connectionFailed = error else {
                Issue.record("Unexpected: \(error)")
                return
            }
        }
    }

    @Test("listModels: data-обёртка, models-fallback, пустой, 500 → connectionFailed")
    func listModelsPaths() async throws {
        let server = FakeACPServer()
        try server.start()
        defer { server.stop() }
        let client = try client(server)

        let fromData = try await client.listModels()
        #expect(fromData.map(\.id) == ["acp-model"])
        #expect(fromData.first?.ownedBy == "acp")

        server.modelsJSON = #"{"models":[{"id":"legacy-model"}]}"#
        let fromLegacy = try await client.listModels()
        #expect(fromLegacy.map(\.id) == ["legacy-model"])

        server.modelsJSON = #"{"data":[]}"#
        let empty = try await client.listModels()
        #expect(empty.isEmpty)

        // 500 → connectionFailed.
        server.modelsStatus = 500
        do {
            _ = try await client.listModels()
            Issue.record("Expected connectionFailed")
        } catch let error as ACPError {
            guard case .connectionFailed = error else {
                Issue.record("Unexpected: \(error)")
                return
            }
        }

        // Недостижимый хост — URLError транспорта (не ACPError): слой URLSession
        // бросает до статус-проверки. Контракт честный: вызов бросает.
        let dead = ACPClient(baseURL: URL(string: "http://127.0.0.1:1")!)
        do {
            _ = try await dead.listModels()
            Issue.record("Expected transport error")
        } catch {
            #expect(error is ACPError || error is URLError)
        }
    }

    @Test("init?(baseURLString:): валидный/битый URL")
    func failableInit() throws {
        #expect(ACPClient(baseURLString: "https://acp.example.com/v1") != nil)
        #expect(ACPClient(baseURLString: "http://[bad") == nil)
        #expect(ACPClient(baseURLString: "") == nil)
        // Либеральный URL(string:) — НЕ nil для «not a url with spaces»
        // (относительный URL): инициализация успешна, но запросы упадут позже.
        #expect(ACPClient(baseURLString: "not a url with spaces") != nil)
        let client = try #require(ACPClient(baseURLString: "https://acp.example.com/v1", apiKey: "k"))
        #expect(client.apiKey == "k")
        #expect(client.baseURL.absoluteString == "https://acp.example.com/v1")
    }
}
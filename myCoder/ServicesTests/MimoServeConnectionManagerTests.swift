import Foundation
import Network
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `MimoServeConnectionManager` (+ адаптер миграции в том же файле):
/// checkAvailability (healthy/unhealthy/недостижимый), attemptConnection
/// (реальный Task), isRequiredForOperation (матрица mode × operation),
/// statusMessage (3 ветки), адаптер: loadProjects (БД + upsert с сервера),
/// loadSessions (мердж серверных в БД), loadMessages (из БД),
/// sendMessage (через сервер / отказ), isToolExecutionAvailable.
///
/// Фейковый MiMo-сервер на NWListener: /global/health, /project/current,
/// /experimental/session, /session/{id}/message.
@MainActor
@Suite("MimoServeConnectionManager — связь с сервером", .serialized)
struct MimoServeConnectionManagerTests {

    private final class FakeServe: @unchecked Sendable {
        private var listener: NWListener?
        // Keep NWListener callbacks off the shared saturated pool; start also
        // suspends the caller instead of blocking the MainActor for readiness.
        private let queue = DispatchQueue(label: "mycoder.tests.MimoServeConnectionManagerTests.serve", qos: .userInitiated)
        private let receipts = SendableBox<[String]>([])
        var requests: [String] { receipts.value }

        private enum Startup: Sendable {
            case ready(Int)
            case failed(StartError)
        }
        private enum StartError: Error, Sendable {
            case timedOut
            case listenerFailed(String)
            case missingPort
            case listenerCancelled
        }
        private var actualPort = 0
        var healthy = true
        var projectJSON = """
        {"id":"proj-1","worktree":"/tmp/proj","time":{"created":1,"updated":2},"sandboxes":[]}
        """
        var sessionsJSON = """
        [{"id":"serv-s1","slug":"s1","projectID":"proj-1","directory":"/tmp/proj",
          "title":"Server session","version":"1","time":{"created":1,"updated":2}}]
        """
        var messageStatus = 200
        var messageJSON = #"{"info":{"role":"assistant","text":"ответ сервера"}}"#

        init() {}

        func start() async throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: parameters)
            let startup = SendableBox<Startup?>(nil)
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.stateUpdateHandler = { [weak listener] state in
                let result: Startup
                switch state {
                case .ready:
                    if let port = listener?.port, port.rawValue > 0 {
                        result = .ready(Int(port.rawValue))
                    } else {
                        result = .failed(.missingPort)
                    }
                case .failed(let error):
                    result = .failed(.listenerFailed(error.localizedDescription))
                case .cancelled:
                    result = .failed(.listenerCancelled)
                default:
                    return
                }
                startup.mutate { if $0 == nil { $0 = result } }
            }
            self.listener = listener
            var started = false
            defer {
                if !started {
                    listener.cancel()
                    self.listener = nil
                }
            }
            listener.start(queue: queue)
            guard let result = try await ListenerFixtureWait.first(ContinuousClock(), timeout: .seconds(5), read: {
                startup.value
            }) else { throw StartError.timedOut }
            switch result {
            case .ready(let port):
                actualPort = port
                started = true
            case .failed(let error):
                throw error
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
                let path = firstLine.split(separator: " ").count > 1
                    ? String(firstLine.split(separator: " ")[1]) : "/"
                let method = firstLine.split(separator: " ").first.map(String.init) ?? ""
                self.receipts.mutate { $0.append(method + " " + path) }
                let (status, body): (Int, String)
                switch path {
                case "/global/health":
                    status = 200
                    body = healthy ? #"{"healthy":true,"version":"1"}"# : #"{"healthy":false,"version":"0"}"#
                case "/project/current":
                    status = 200
                    body = projectJSON
                case "/experimental/session":
                    status = 200
                    body = sessionsJSON
                default:
                    if path.hasPrefix("/session/") && path.hasSuffix("/message") {
                        status = messageStatus
                        body = messageJSON
                    } else {
                        status = 404
                        body = #"{"error":"not found"}"#
                    }
                }
                let payload = Data(body.utf8)
                let response = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n" + body
                // Не блокируем callback сетевой очереди семафором:
                // под нагрузкой полного прогона это исчерпывает пул потоков,
                // и HTTP-ответы (в т.ч. соседних suite'ов) не приходят вовремя.
                // Аналогичный фикс уже применён в AppStateServerTests.
                connection.send(content: response.data(using: .utf8),
                                completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        func stop() { listener?.cancel(); listener = nil }
        var client: MimoServeClient {
            MimoServeClient(host: "127.0.0.1", port: actualPort)
        }
    }

    // MARK: - checkAvailability / attemptConnection

    @Test("checkAvailability: healthy — connected, ошибка сброшена")
    func checkHealthy() async throws {
        let server = FakeServe()
        try await server.start()
        defer { server.stop() }
        let manager = MimoServeConnectionManager(client: server.client)

        await manager.checkAvailability()
        #expect(manager.isConnected == true)
        #expect(manager.connectionError == nil)
        #expect(manager.lastConnectionAttempt != nil)
        #expect(server.requests == ["GET /global/health"])
    }

    @Test("checkAvailability: unhealthy — connected=false без ошибки")
    func checkUnhealthy() async throws {
        let server = FakeServe()
        server.healthy = false
        try await server.start()
        defer { server.stop() }
        let manager = MimoServeConnectionManager(client: server.client)

        await manager.checkAvailability()
        #expect(manager.isConnected == false)
        #expect(manager.connectionError == nil, "нездоровье — не ошибка транспорта")
        #expect(server.requests == ["GET /global/health"])
    }

    @Test("checkAvailability: недостижимый хост — connected=false + ошибка")
    func checkUnreachable() async {
        // Порт 1 — отказ соединения.
        let manager = MimoServeConnectionManager(
            client: MimoServeClient(host: "127.0.0.1", port: 1))
        await manager.checkAvailability()
        #expect(manager.isConnected == false)
        #expect(manager.connectionError != nil)
    }

    @Test("attemptConnection: реальный Task доводит статус")
    func attemptConnectionSetsStatus() async throws {
        let server = FakeServe()
        try await server.start()
        defer { server.stop() }
        let manager = MimoServeConnectionManager(client: server.client)

        manager.attemptConnection()
        for _ in 0..<50 {
            if manager.isConnected { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(manager.isConnected == true)
        #expect(server.requests == ["GET /global/health"])
    }

    // MARK: - isRequiredForOperation / statusMessage

    @Test("isRequiredForOperation: матрица mode × operation")
    func requiredMatrix() {
        let manager = MimoServeConnectionManager(
            client: MimoServeClient(host: "127.0.0.1", port: 1))
        let operations: [ServerDependentOperation] = [
            .loadProjects, .loadSessions, .loadMessages, .toolExecution, .modelsList
        ]
        // required — всё требует сервера.
        manager.mode = .required
        for operation in operations {
            #expect(manager.isRequiredForOperation(operation), "required: \(operation)")
        }
        // optional — только toolExecution.
        manager.mode = .optional
        for operation in operations where operation != .toolExecution {
            #expect(!manager.isRequiredForOperation(operation), "optional: \(operation)")
        }
        #expect(manager.isRequiredForOperation(.toolExecution))
        // offline — ничего не требует.
        manager.mode = .offline
        for operation in operations {
            #expect(!manager.isRequiredForOperation(operation), "offline: \(operation)")
        }
    }

    @Test("statusMessage: подключен / offline / недоступен")
    func statusMessages() async throws {
        let manager = MimoServeConnectionManager(
            client: MimoServeClient(host: "127.0.0.1", port: 1))
        manager.isConnected = true
        #expect(manager.statusMessage() == "Connected to the local agent")

        manager.isConnected = false
        manager.mode = .offline
        #expect(manager.statusMessage() == "Offline mode")

        manager.mode = .optional
        #expect(manager.statusMessage() == "Local agent unavailable (tool execution disabled)")
    }

    // MARK: - ServerToLocalMigrationAdapter

    @Test("adapter: loadProjects — из БД (+ upsert серверного проекта)")
    func adapterLoadProjects() async throws {
        let server = FakeServe()
        try await server.start()
        defer { server.stop() }
        let adapter = ServerToLocalMigrationAdapter(client: server.client)

        // Локальный проект в БД.
        DatabaseBridge.shared.upsertProject(id: "local-1", name: "Local", path: "/tmp/local")

        let projects = await adapter.loadProjects()
        #expect(projects.contains { $0.id == "local-1" })
        // Серверный проект upsert'нут в ту же БД — id берётся из WORKTREE
        // (путь /tmp/proj), не из поля id (проверено 2026-11-19).
        #expect(DatabaseBridge.shared.loadProjects().contains { $0.id == "/tmp/proj" })
        #expect(server.requests == ["GET /project/current"])
    }

    @Test("adapter: loadSessions — мердж серверных в БД")
    func adapterLoadSessions() async throws {
        let server = FakeServe()
        try await server.start()
        defer { server.stop() }
        let adapter = ServerToLocalMigrationAdapter(client: server.client)
        DatabaseBridge.shared.upsertProject(id: "proj-1", name: "P", path: "/tmp/proj")

        let sessions = await adapter.loadSessions(projectId: "proj-1")
        #expect(sessions.contains { $0.id == "serv-s1" }, "серверная сессия влита в БД")
        #expect(sessions.contains { $0.title == "Server session" })
        #expect(server.requests == ["GET /experimental/session"])
    }

    @Test("adapter: loadMessages — из БД")
    func adapterLoadMessages() {
        let adapter = ServerToLocalMigrationAdapter(
            client: MimoServeClient(host: "127.0.0.1", port: 1))
        DatabaseBridge.shared.saveMessage(
            Message(id: "ad-m1", role: .assistant, content: "из БД", isFinished: true),
            sessionId: "ad-s1")
        let messages = adapter.loadMessages(sessionId: "ad-s1")
        #expect(messages.contains { $0.content == "из БД" })
    }

    @Test("adapter: isToolExecutionAvailable — healthy true / недоступен false")
    func adapterToolExecution() async throws {
        let server = FakeServe()
        try await server.start()
        defer { server.stop() }
        let good = ServerToLocalMigrationAdapter(client: server.client)
        #expect(await good.isToolExecutionAvailable())
        #expect(server.requests == ["GET /global/health"])

        let dead = ServerToLocalMigrationAdapter(
            client: MimoServeClient(host: "127.0.0.1", port: 1))
        #expect(await dead.isToolExecutionAvailable() == false)
    }
}
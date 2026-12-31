import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("AppState Server Integration", .serialized)
struct AppStateServerTests {

    // MARK: - AppState Properties

    @Test("AppState initializes with empty state")
    func emptyState() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.projects.isEmpty)
        #expect(state.serverConnected == false)
    }

    @Test("AppState has mimo client")
    func hasClient() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.serverHost == "127.0.0.1")
        #expect(state.serverPort == 4096)
    }

    @Test("AppState default server address")
    func defaultServerAddress() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.serverHost == "127.0.0.1")
        #expect(state.serverPort == 4096)
    }

    // MARK: - Server Connection State

    @Test("ServerConnected transitions correctly")
    func connectionState() {
        let state = AppState(defaults: TestDefaults(#function))

        state.serverConnected = true
        #expect(state.serverConnected)

        state.serverConnected = false
        #expect(!state.serverConnected)
    }

    // MARK: - Projects from Server

    @Test("AppState can hold server projects")
    func serverProjects() {
        let state = AppState(defaults: TestDefaults(#function))
        let project = Project(id: "test", name: "Test", path: "/test")
        state.projects = [project]
        #expect(state.projects.count == 1)
        #expect(state.projects[0].id == "test")
    }

    @Test("AppState can hold sessions")
    func serverSessions() {
        let state = AppState(defaults: TestDefaults(#function))
        let session = ChatSession(id: "ses_1", title: "Test Session")
        state.sessions = [session]
        #expect(state.sessions.count == 1)
        #expect(state.sessions[0].id == "ses_1")
    }

    // MARK: - Model List

    @Test("Available models list merges server and custom")
    func modelList() {
        let state = AppState(defaults: TestDefaults(#function))
        state.serverProviders = [
            MimoProviderResponse(
                id: "mimo",
                name: "MiMo",
                models: [
                    "GLM-5.2": MimoProviderModel(id: "GLM-5.2"),
                    "GLM-5": MimoProviderModel(id: "GLM-5")
                ]
            )
        ]
        state.customProviders = [
            CustomProvider(name: "Custom", type: .openAI, baseURL: "https://example.com", models: ["GPT-4o"])
        ]
        #expect(state.availableModels.count == 3)
        #expect(state.availableModels.contains("GLM-5.2"))
        #expect(state.availableModels.contains("GPT-4o"))
    }

    // MARK: - New MiMo Features

    @Test("AppState has workspaces")
    func hasWorkspaces() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.workspaces.isEmpty)
    }

    @Test("AppState has settings")
    func hasSettings() {
        let state = AppState(defaults: TestDefaults(#function))
        #expect(state.settings.theme == .dark)
        #expect(state.accessLevel == .askBeforeChanges)
        #expect(state.selectedVariant == "high")
    }

    @Test("AppState settings tab")
    func settingsTab() {
        let state = AppState(defaults: TestDefaults(#function))
        state.settingsTab = .modelSettings
        #expect(state.settingsTab == .modelSettings)
    }

    @Test("Bootstrap backs up unreadable settings only in its own domain")
    func startupBackupRemainsScoped() {
        let own = TestDefaults(#function)
        let neighbor = TestDefaults(#function)
        let unreadable = Data("fixture unreadable settings".utf8)
        let previousBackup = Data("neighbor backup".utf8)
        own.set(unreadable, forKey: "com.mycoder.settings")
        own.set("fixture-variant", forKey: "com.mycoder.selectedVariant")
        neighbor.set(previousBackup, forKey: AppSettings.unreadableBackupKey)
        neighbor.set("neighbor-variant", forKey: "com.mycoder.selectedVariant")

        let state = AppState(defaults: own)

        #expect(state.selectedVariant == "fixture-variant")
        #expect(own.data(forKey: AppSettings.unreadableBackupKey) == unreadable)
        #expect(neighbor.data(forKey: AppSettings.unreadableBackupKey) == previousBackup)
        #expect(neighbor.string(forKey: "com.mycoder.selectedVariant") == "neighbor-variant")
    }
}

import Foundation
import Network
import Testing
@testable import myCoder

/// Покрытие `AppState+Server` (подключение к локальному serve + каталоги):
/// serverConnectionEnabled (opt-in defaults), connectToServer (выключено →
/// false без сети; healthy fake-server → true + syncAccessLevelFromServer
/// применил permission с /global/config; unhealthy → false),
/// loadSessionsFromServer (коннект есть → мердж серверных сессий со
/// СТОЙКИМИ standalone; менеджера нет → только локальная БД),
/// loadModelsFromServer (healthy → провайдеры в память и в defaults;
/// сервер лежит → catch-ветка, список не тронут).
///
/// Фейковый MiMo-сервер на NWListener (путь из MimoServeConnectionManagerTests):
/// /global/health, /global/config, /config/providers, /experimental/session.
@MainActor
@Suite("AppState+Server — подключение и каталоги", .serialized)
struct AppStateServerConnectionTests {

    private final class FakeServe: @unchecked Sendable {
        private var listener: NWListener?
        // Keep NWListener callbacks off the shared saturated pool; start also
        // suspends the caller instead of blocking the MainActor for readiness.
        private let queue = DispatchQueue(label: "mycoder.tests.AppStateServerTests.serve", qos: .userInitiated)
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
        private(set) var actualPort = 0
        var healthy = true
        var globalConfigJSON = #"{"permission":{"edit":"allow","bash":"ask","webfetch":"allow"}}"#
        var providersJSON = #"{"providers":[{"id":"fake-p","name":"Fake","models":{}}]}"#
        var sessionsJSON = """
        [{"id":"serv-s1","slug":"s1","projectID":"","directory":"/tmp/proj",
          "title":"Server session","version":"1","time":{"created":1,"updated":2}}]
        """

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

        func stop() { listener?.cancel(); listener = nil }

        private func handle(_ connection: NWConnection) {
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, _, _ in
                guard let self, let data, !data.isEmpty else {
                    connection.cancel(); return
                }
                let request = String(decoding: data, as: UTF8.self)
                let firstLine = request.components(separatedBy: "\r\n").first ?? ""
                let parts = firstLine.split(separator: " ")
                let path = parts.count > 1 ? String(parts[1]) : "/"
                let method = parts.first.map(String.init) ?? ""
                self.receipts.mutate { $0.append(method + " " + path) }
                let (status, contentType, body): (Int, String, String)
                switch path {
                case "/global/health":
                    status = 200
                    contentType = "application/json"
                    body = healthy
                        ? #"{"healthy":true,"version":"test"}"#
                        : #"{"healthy":false,"version":"test"}"#
                case "/global/config":
                    status = 200; contentType = "application/json"; body = globalConfigJSON
                case "/config/providers":
                    status = 200; contentType = "application/json"; body = providersJSON
                case "/experimental/session":
                    status = 200; contentType = "application/json"; body = sessionsJSON
                default:
                    status = 404; contentType = "application/json"; body = #"{"error":"nope"}"#
                }
                let payload = Data(body.utf8)
                let response = "HTTP/1.1 \(status) X\r\nContent-Type: \(contentType)\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                    + body
                // Не блокируем callback сетевой очереди семафором:
                // под нагрузкой полного прогона это исчерпывает пул потоков,
                // и клиентский `client.sessions()` падает вместо синка.
                connection.send(content: response.data(using: .utf8),
                                completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("srv"))
    }

    /// Направляет состояние на фейковый сервер (реальный MimoServeClient).
    /// Увеличенный таймаут: под нагрузкой полного прогона 10с не хватает даже
    /// на localhost (дефолт прода не меняется — только тестовый client).
    private func bind(_ state: AppState, to server: FakeServe) throws {
        let client = MimoServeClient(host: "127.0.0.1", port: server.actualPort,
                                     requestTimeout: 60)
        state.mimoClient = client
        state.serverConnectionManager = MimoServeConnectionManager(client: client)
    }

    /// TEST-ONLY fake: отдаёт фиксированные сессии напрямую, без реального HTTP.
    /// В проде не используется. Убирает load-dependent гонку, когда `FakeServe`
    /// не успевает ответить под нагрузкой полного прогона и `try?` в адаптере
    /// молча теряет синк. Реальный HTTP-транспорт покрыт отдельными HTTP-тестами.
    private final class FakeSessionsClient: MimoServeClient {
        private let canned: [MimoSessionResponse]
        init(sessions: [MimoSessionResponse]) {
            self.canned = sessions
            super.init(host: "127.0.0.1", port: 0, requestTimeout: 1)
        }
        override func sessions() async throws -> [MimoSessionResponse] { canned }
    }

    // MARK: - opt-in

    @Test("serverConnectionEnabled: opt-in из изолированных defaults")
    func connectionEnabledFlag() {
        let on = TestDefaults("srv-on")
        on.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        #expect(AppState.serverConnectionEnabled(defaults: on))

        let off = TestDefaults("srv-off")
        #expect(AppState.serverConnectionEnabled(defaults: off) == false)
    }

    // MARK: - connectToServer

    @Test("connectToServer: соединение выключено — offline без сети")
    func connectDisabled() async {
        let state = makeState()
        state.serverConnectionManager = nil
        await state.connectToServer()
        #expect(state.serverConnected == false)
    }

    @Test("connectToServer: healthy fake → connected + syncAccessLevel")
    func connectHealthy() async throws {
        let server = FakeServe()
        try await server.start()
        defer { server.stop() }
        let state = makeState()
        try bind(state, to: server)
        state.defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")

        await state.connectToServer()

        #expect(state.serverConnected == true)
        // syncAccessLevelFromServer применил permission с /global/config:
        // edit=allow, bash=ask → .editAutomatically (AccessLevelPermissionLogic).
        #expect(state.accessLevel == .editAutomatically)
        #expect(server.requests == ["GET /global/health", "GET /global/config"])
    }

    @Test("connectToServer: unhealthy fake → false")
    func connectUnhealthy() async throws {
        let server = FakeServe()
        server.healthy = false
        try await server.start()
        defer { server.stop() }
        let state = makeState()
        try bind(state, to: server)
        state.defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")

        await state.connectToServer()

        #expect(state.serverConnected == false)
        #expect(server.requests == ["GET /global/health"])
    }

    // MARK: - loadSessionsFromServer

    @Test("loadSessionsFromServer: серверные сессии + standalone сохранены")
    func loadSessionsMerged() async throws {
        let state = makeState()
        // TEST-ONLY fake вместо реального HTTP: детерминированная сессия без
        // гонки слушателя под нагрузкой полного прогона. ID уникален: общий
        // `serv-s1` из MimoServeConnectionManagerTests оседает в той же тестовой
        // БД под другим проектом, а createSession при duplicate — намеренный
        // no-op, поэтому «переселить» строку нельзя (чистим тестовые данные).
        let serverID = "serv-s1-merge-\(UUID().uuidString.prefix(8))"
        let serverSession = MimoSessionResponse(
            id: serverID, slug: "s1", projectID: "", directory: "/tmp/proj",
            title: "Server session", version: "1", summary: nil,
            time: MimoTimeRange(created: 1, updated: 2), project: nil, parentID: nil)
        let client = FakeSessionsClient(sessions: [serverSession])
        state.mimoClient = client
        state.serverConnectionManager = MimoServeConnectionManager(client: client)
        // Пользователь разрешил синхронизацию; проверка здоровья прошла.
        state.defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        state.serverConnectionManager?.isConnected = true
        // Выбранный workspace — синк идёт только при наличии выбранного.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-srv-merge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        state.addWorkspace(path: root.path)
        // Standalone-чат, который синк не должен схлопнуть.
        let standalone = state.createStandaloneSession(title: "Solo chat")
        _ = standalone

        await state.loadSessionsFromServer()

        #expect(state.sessions.contains { $0.id == serverID }, "серверная сессия подмешана")
        #expect(state.sessions.contains { $0.title == "Solo chat" },
                "standalone пережил синк (аудит 2026-09-09)")
    }

    @Test("loadSessionsFromServer: менеджера нет — только локальная БД")
    func loadSessionsNoManager() async throws {
        let state = makeState()
        state.serverConnectionManager = nil
        await state.loadSessionsFromServer()
        // Локальная загрузка отработала без сети — состояние живо.
        #expect(state.sessions.isEmpty)
    }

    // MARK: - loadModelsFromServer

    @Test("loadModelsFromServer: healthy → провайдеры в память и defaults")
    func loadModelsHappy() async throws {
        let server = FakeServe()
        try await server.start()
        defer { server.stop() }
        let state = makeState()
        try bind(state, to: server)

        await state.loadModelsFromServer()

        #expect(state.serverProviders.map(\.id) == ["fake-p"])
        #expect(state.defaults.data(forKey: ServerProviderCatalogStore.storageKey) != nil,
                "каталог провайдеров сохранён в defaults")
        #expect(server.requests == ["GET /config/providers"])
    }

    @Test("loadModelsFromServer: сервер лежит — catch-ветка, список цел")
    func loadModelsServerDown() async throws {
        let state = makeState()
        // Порт без слушателя: connect бросает быстро (ECONNREFUSED).
        let client = MimoServeClient(host: "127.0.0.1", port: 1)
        state.mimoClient = client
        state.serverProviders = []

        await state.loadModelsFromServer()

        #expect(state.serverProviders.isEmpty)
    }
}
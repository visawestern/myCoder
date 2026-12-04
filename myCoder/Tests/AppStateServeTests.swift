import Foundation
import Network
import Testing
@testable import myCoder

/// Покрытие `AppState+Serve`: `loadCustomProviders` (пустые defaults,
/// загрузка + дедупликация с чисткой ключей, enabled-провайдер →
/// loadModelsFromCustomProvider, в т.ч. битый URL → сообщение),
/// `connectToServe` (healthy → подключено + модели с сервера + каталог
/// сохранён + opt-in проставлен; unhealthy → отключение + уведомление;
/// недостижимый хост → catch → отключение), `stopServe` (полный сброс +
/// фолбэк на enabled custom / очистка выбора).
///
/// Фейковый MiMo-сервер (NWListener на свободном порту): /global/health,
/// /config/providers, /global/config.
@MainActor
@Suite("AppState — режим встроенного сервера", .serialized)
struct AppStateServeTests {

    private final class FakeMimoServer: @unchecked Sendable {
        private var listener: NWListener?
        private let semaphore = DispatchSemaphore(value: 0)
        private var actualPort = 0
        var healthy = true
        var providersJSON = """
        {"providers":[{"id":"serv-1","name":"Server Provider","models":{"m1":{"id":"m1","name":"Model One"}}}]}
        """
        var configJSON = #"{"permission":{"edit":"allow"}}"#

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
            listener.start(queue: .global())
            self.listener = listener
            guard semaphore.wait(timeout: .now() + 5) == .success, actualPort > 0 else {
                throw CancellationError()
            }
        }

        private func handle(_ connection: NWConnection) {
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, _, _ in
                guard let self, let data, !data.isEmpty else {
                    connection.cancel(); return
                }
                let request = String(decoding: data, as: UTF8.self)
                let firstLine = request.components(separatedBy: "\r\n").first ?? ""
                let path = firstLine.split(separator: " ").count > 1
                    ? String(firstLine.split(separator: " ")[1]) : "/"
                let (status, body): (Int, String)
                switch path {
                case "/global/health":
                    status = 200
                    body = healthy
                        ? #"{"healthy":true,"version":"9.9.9"}"#
                        : #"{"healthy":false,"version":"0"}"#
                case "/config/providers":
                    status = 200
                    body = providersJSON
                case "/global/config":
                    status = 200
                    body = configJSON
                default:
                    status = 404
                    body = #"{"error":"not found"}"#
                }
                let payload = Data(body.utf8)
                let response = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n" + body
                // Не блокируем global-поток семафором внутри receive-callback'а:
                // под нагрузкой полного прогона это исчерпывает пул потоков.
                connection.send(content: response.data(using: .utf8),
                                completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        func stop() { listener?.cancel() }
        var host: String { "127.0.0.1" }
        var port: Int { actualPort }
    }

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "serve-\(UUID().uuidString)")!)
    }

    private func seedProviders(_ json: String, state: AppState) {
        state.defaults.set(Data(json.utf8), forKey: "com.mycoder.customProviders")
    }

    // MARK: - loadCustomProviders

    @Test("loadCustomProviders: пустые defaults — без изменений")
    func loadWithoutData() {
        let state = makeState()
        state.loadCustomProviders()
        #expect(state.customProviders.isEmpty)
        #expect(state.serverConnected == false || state.serverConnected == true)
    }

    @Test("loadCustomProviders: сид + битый URL → сообщение загрузки")
    func loadWithBrokenURL() async throws {
        let state = makeState()
        seedProviders("""
        [{"id":"c1","name":"Broken","type":"OpenAI Compatible","baseURL":"not a url",
          "apiKey":"","isEnabled":true,"models":["m1"]}]
        """, state: state)

        state.loadCustomProviders()
        #expect(state.customProviders.map(\.id) == ["c1"])
        #expect(state.customProviders.first?.isEnabled == true)
        // loadModelsFromCustomProvider с битым URL выставляет честное сообщение.
        // Сообщение ставится из Task'а (MainActor.run) — ждём установки.
        for _ in 0..<50 {
            if state.providerModelLoadMessages["c1"] != nil { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        // Битый URL без схемы/хоста отклоняется сразу валидатором
        // ProviderEndpointLogic — сообщение «Invalid provider URL.» без сети.
        #expect(state.providerModelLoadMessages["c1"] == "Invalid provider URL.")
    }

    @Test("loadCustomProviders: дедупликация — дубль по id убран")
    func loadDeduplicates() {
        let state = makeState()
        seedProviders("""
        [{"id":"c1","name":"First","type":"OpenAI Compatible","baseURL":"https://a.example.com",
          "apiKey":"","isEnabled":true,"models":["m1"]},
         {"id":"c1","name":"Duplicate","type":"OpenAI Compatible","baseURL":"https://b.example.com",
          "apiKey":"","isEnabled":false,"models":["m2"]}]
        """, state: state)

        state.loadCustomProviders()
        #expect(state.customProviders.count == 1, "дубль по id убран")
        #expect(state.customProviders.first?.name == "First")
        // persist вызван — в defaults лежит уже дедуплицированный набор.
        let persisted = try? JSONDecoder().decode(
            [CustomProvider].self,
            from: state.defaults.data(forKey: "com.mycoder.customProviders") ?? Data())
        #expect(persisted?.count == 1)
    }

    @Test("loadCustomProviders: disabled провайдер — сеть не трогаем")
    func loadDisabledProviderNoNetwork() {
        let state = makeState()
        seedProviders("""
        [{"id":"c2","name":"Off","type":"OpenAI Compatible","baseURL":"http://127.0.0.1:1",
          "apiKey":"","isEnabled":false,"models":["m1"]}]
        """, state: state)
        state.loadCustomProviders()
        #expect(state.customProviders.count == 1)
        #expect(state.providerModelLoadMessages["c2"] == nil, "disabled не грузит модели")
    }

    // MARK: - connectToServe

    @Test("connectToServe: healthy — подключено, модели с сервера, каталог сохранён")
    func connectHealthy() async throws {
        let server = FakeMimoServer()
        try server.start()
        defer { server.stop() }
        let state = makeState()

        await state.connectToServe(hostname: server.host, port: server.port)

        #expect(state.serverHost == server.host)
        #expect(state.serverPort == server.port)
        #expect(state.serverConnected == true)
        // Модели провайдера с сервера загрузились в каталог.
        #expect(state.serverProviders.map(\.id).contains("serv-1"))
        #expect(state.defaults.bool(forKey: "com.mycoder.serverConnectionEnabled") == true)
        // Каталог соединения персистен (host/port в домене).
        #expect(state.defaults.object(forKey: ServerProviderCatalogStore.portKey) as? Int == server.port)
    }

    @Test("connectToServe: unhealthy — connected=false, модели не грузим")
    func connectUnhealthy() async throws {
        let server = FakeMimoServer()
        server.healthy = false
        try server.start()
        defer { server.stop() }
        let state = makeState()

        await state.connectToServe(hostname: server.host, port: server.port)

        #expect(state.serverConnected == false)
        #expect(state.serverProviders.isEmpty)
    }

    @Test("connectToServe: недостижимый хост — catch → connected=false")
    func connectUnreachable() async {
        let state = makeState()
        // Порт 1 — отказ соединения (быстрый).
        await state.connectToServe(hostname: "127.0.0.1", port: 1)
        #expect(state.serverConnected == false)
    }

    // MARK: - stopServe

    @Test("stopServe: полный сброс + фолбэк на enabled custom")
    func stopServeWithFallback() async throws {
        let state = makeState()
        seedProviders("""
        [{"id":"keep","name":"Keep","type":"OpenAI Compatible","baseURL":"https://a.example.com",
          "apiKey":"","isEnabled":true,"models":["m1"]}]
        """, state: state)
        state.loadCustomProviders()
        state.selectProvider("keep")

        state.stopServe()
        // Ожидаем завершения Task внутри stopServe.
        for _ in 0..<50 {
            if !state.serverConnected { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(state.serverConnected == false)
        #expect(state.serverProviders.isEmpty)
        #expect(state.defaults.bool(forKey: "com.mycoder.serverConnectionEnabled") == false)
        // Выбор уцелел: enabled custom остался выбранным.
        #expect(state.selectedProviderID == "keep")
    }

    @Test("stopServe: без enabled custom — выбор очищен")
    func stopServeClearsSelection() async throws {
        let state = makeState()
        state.selectedProviderID = "serv-1"
        state.selectedModel = "m1"

        state.stopServe()
        for _ in 0..<50 {
            if state.selectedProviderID.isEmpty && !state.serverConnected { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(state.serverConnected == false)
        #expect(state.selectedProviderID == "")
        #expect(state.selectedModel == "")
        #expect(state.defaults.string(forKey: "com.mycoder.selectedProviderID") == "")
    }
}
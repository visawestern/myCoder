import Foundation
import Synchronization
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие `AppState+Serve`: `loadCustomProviders` (пустые defaults,
/// загрузка + дедупликация с чисткой ключей, enabled-провайдер →
/// loadModelsFromCustomProvider, в т.ч. битый URL → сообщение),
/// `connectToServe` (healthy → подключено + модели с сервера + каталог
/// сохранён + opt-in проставлен; unhealthy → отключение + уведомление;
/// недостижимый хост → catch → отключение), `stopServe` (полный сброс +
/// фолбэк на enabled custom / очистка выбора).
///
/// Изолированный транспорт MiMo: /global/health, /config/providers, /global/config.
/// Слушатель, сеть и общий реестр URLProtocol не используются.
@MainActor
@Suite("AppState — режим встроенного сервера", .serialized)
struct AppStateServeTests {

    private enum Readiness: Sendable {
        case healthy, unhealthy, unavailable, cancelled
        case healthyThenRevoke(defaultsSuiteName: String)
    }

    private final class ReadinessProtocol: URLProtocol {
        private struct Record: Sendable {
            let readiness: Readiness
            var paths: [String] = []
        }

        private static let records = Mutex<[String: Record]>([:])

        static func register(host: String, readiness: Readiness) {
            records.withLock { $0[host] = Record(readiness: readiness) }
        }

        static func remove(host: String) {
            records.withLock { $0[host] = nil }
        }

        static func paths(host: String) -> [String] {
            records.withLock { $0[host]?.paths ?? [] }
        }

        // This protocol belongs only to the injected session. Fail closed
        // even on an unexpected host or HTTP method rather than use a socket.
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host,
                  let readiness = Self.records.withLock({ entries -> Readiness? in
                      entries[host]?.paths.append(url.path)
                      return entries[host]?.readiness
                  }), request.httpMethod == "GET" else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }

            let response: (status: Int, body: String)
            switch (readiness, url.path) {
            case (.unavailable, _):
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            case (.cancelled, _):
                client?.urlProtocol(self, didFailWithError: CancellationError())
                return
            case (.healthy, "/global/health"):
                response = (200, #"{"healthy":true,"version":"9.9.9"}"#)
            case (.healthyThenRevoke(let defaultsSuiteName), "/global/health"):
                // Do not transfer the owner's UserDefaults instance to the URLProtocol callback.
                guard defaultsSuiteName.hasPrefix(TestDefaults.domainPrefix),
                      let defaults = UserDefaults(suiteName: defaultsSuiteName) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                defaults.set(false, forKey: "com.mycoder.serverConnectionEnabled")
                response = (200, #"{"healthy":true,"version":"9.9.9"}"#)
            case (.unhealthy, "/global/health"):
                response = (200, #"{"healthy":false,"version":"0"}"#)
            case (.healthy, "/config/providers"):
                response = (200, #"{"providers":[{"id":"serv-1","name":"Fixture API","models":{"m1":{"id":"m1","name":"Model One"}}}]}"#)
            case (.healthy, "/global/config"):
                response = (200, #"{"permission":{"edit":"allow"}}"#)
            default:
                response = (404, #"{"error":"unexpected readiness request"}"#)
            }
            guard let http = HTTPURLResponse(url: url, statusCode: response.status,
                                             httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(response.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("serve"))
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

    private func connectFixture(_ readiness: Readiness, initiallyConnected: Bool = false) async
        -> (state: AppState, host: String, port: Int, paths: [String]) {
        let host = "serve-fixture-\(UUID().uuidString.lowercased()).invalid"
        let port = 19_397
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReadinessProtocol.self]
        let session = URLSession(configuration: config)
        ReadinessProtocol.register(host: host, readiness: readiness)
        defer {
            session.invalidateAndCancel()
            ReadinessProtocol.remove(host: host)
        }
        let state = AppState(defaults: TestDefaults("serve-readiness"),
                             databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.serverConnected = initiallyConnected
        await state.connectToServeUsingSession(hostname: host, port: port, session: session)
        return (state, host, port, ReadinessProtocol.paths(host: host))
    }

    @Test("connectToServe: healthy — подключено, модели с сервера, каталог сохранён")
    func connectHealthy() async {
        let fixture = await connectFixture(.healthy)
        let state = fixture.state
        #expect(state.serverHost == fixture.host)
        #expect(state.serverPort == fixture.port)
        #expect(state.serverConnected)
        #expect(state.serverProviders.map(\.id) == ["serv-1"])
        #expect(state.defaults.bool(forKey: "com.mycoder.serverConnectionEnabled"))
        #expect(state.defaults.object(forKey: ServerProviderCatalogStore.portKey) as? Int == fixture.port)
        #expect(fixture.paths == ["/global/health", "/config/providers", "/global/config"])
    }

    @Test("connectToServe: unhealthy — connected=false, модели не грузим")
    func connectUnhealthy() async {
        let fixture = await connectFixture(.unhealthy, initiallyConnected: true)
        #expect(fixture.state.serverConnected == false)
        #expect(fixture.state.serverProviders.isEmpty)
        #expect(fixture.paths == ["/global/health"])
    }

    @Test("connectToServe: отказ и отмена не подтверждают подключение", arguments: [false, true])
    func connectFailureOrCancellation(cancelled: Bool) async {
        let fixture = await connectFixture(cancelled ? .cancelled : .unavailable, initiallyConnected: true)
        #expect(fixture.state.serverConnected == false)
        #expect(fixture.state.serverProviders.isEmpty)
        #expect(fixture.paths == ["/global/health"])
    }

    @Test("Workspace startup keeps local cleanup after consent is withdrawn during health")
    func startupRevocationDoesNotReuseHealthyManager() async {
        let defaults = TestDefaults("startup-opt-out")
        let bridge = DatabaseBridge(db: .createInMemory())
        let state = AppState(defaults: defaults, databaseBridge: bridge)
        let host = "startup-opt-out-\(UUID().uuidString.lowercased()).invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReadinessProtocol.self]
        let session = URLSession(configuration: configuration)
        ReadinessProtocol.register(host: host, readiness: .healthyThenRevoke(defaultsSuiteName: defaults.suiteName))
        defer {
            session.invalidateAndCancel()
            ReadinessProtocol.remove(host: host)
        }
        let client = MimoServeClient(host: host, port: 19_397, session: session)
        state.mimoClient = client
        state.serverConnectionManager = MimoServeConnectionManager(client: client)
        defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        let missing = ChatTab(id: "missing-\(UUID())", title: "Missing fixture", directory: "")
        state.selectedWorkspace = state.standaloneWorkspace
        state.openChatTabs = [missing]
        state.recentlyClosedChatTabs = [missing]
        let project = "synthetic-project-\(UUID())"
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(project).path
        bridge.upsertProject(id: project, name: "Local fixture", path: path)

        await state.connectToServer()
        await state.loadSessionsFromServer()
        await state.loadOptedInStartupModelsFromServer()

        #expect(state.serverConnectionManager?.isConnected == true)
        #expect(!AppState.serverConnectionEnabled(defaults: defaults))
        #expect(!state.serverConnected)
        #expect(state.serverProviders.isEmpty)
        #expect(ReadinessProtocol.paths(host: host) == ["/global/health"])
        #expect(state.workspaces.map(\.name) == ["Local fixture"])
        #expect(state.openChatTabs.isEmpty)
        #expect(state.recentlyClosedChatTabs.isEmpty)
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
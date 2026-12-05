import Foundation
import Testing
@testable import myCoder

/// Покрытие HTTP-браузерных ручек `MyCoderAPIServer+Browser` против ФЕЙКОВОГО
/// движка: guard'ы «app not ready», парсинг тел запросов, ветки форм ответа
/// `evaluate`, вердикты сохранения сессии, inspect/discover-models и
/// add-account. Каждый тест детерминированно задаёт canned-ответы «страницы»
/// через `FakeAPIServerEngine.Engine.set`.
///
/// Входы: фейковый Chromium.app + python-сервер протокола, изолированные
/// defaults и `__myCoderAppState`. Выходы: JSON-ответы ручек и состояние
/// хранилища провайдеров. Зависимости: python3, EngineStatusCenter.
@MainActor
@Suite("MyCoderAPIServer — browser API против фейкового движка", .serialized)
struct MyCoderAPIServerBrowserAPITests {

    /// WebProviderStore сидит в STANDARD defaults (`com.mycoder.webProviders`),
    /// а {save} персистит на диск. Прежние прогоны оставляли сиды ("bapi1" и
    /// братья) между запусками, и чужие suite'ы, читающие providerOptions
    /// через AppState() со standard-доменом, падали ("web:bapi1" в списке —
    /// проверено 2026-11-19: AppStateCustomProvidersTests.renameCustomModel).
    /// Стартуем с чистого хранилища каждый прогон.
    init() {
        WebProviderStore.save([])
        UserDefaults.standard.removeObject(forKey: WebProviderStore.storageKey)
        // Соседние suite'ы в параллели переводят общий EngineStatusCenter —
        // без инъекции engineBridge() этой suite'ы мигал not-ready и тесты
        // evaluate/inspect падали на purом прогоне. Готовность движка здесь
        // задаёт фейк, а не глобальное состояние процесса.
        server.isEngineReadyForBridge = { true }
    }

    private let server = MyCoderAPIServer.shared

    // MARK: - helpers

    private func kimiConfig(id: String = "bapi1",
                            displayName: String = "Kimi",
                            models: [WebProviderModel] = []) -> WebProviderConfig {
        WebProviderConfig(id: id, vendor: .kimi, displayName: displayName,
                          discoveredModels: models)
    }

    private func json(_ response: String) -> [String: Any] {
        BrowserAPIHarness.json(response)
    }

    private func body(_ dict: [String: Any]) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: dict)) ?? Data(),
               encoding: .utf8) ?? ""
    }

    /// Текст ошибки из JSON-ответа (удобно для #expect без вложенных кастов).
    private func errorText(_ response: String) -> String {
        json(response)["error"] as? String ?? ""
    }

    // MARK: - guard'ы без движка

    @Test("screenshot: без окна — ошибка захвата, path= из query вырезается")
    func screenshotWithoutWindow() async throws {
        __myCoderAppState = nil
        let response = await BrowserAPIHarness.withAppState { await server.handleScreenshot(query: "path=~/out.png&mode=fast") }
        let payload = json(response)
        #expect(payload["ok"] as? Bool == false)
        #expect((payload["error"] as? String ?? "").contains("no visible window"))
    }

    @Test("screenshot: без path= — целевой файл по умолчанию")
    func screenshotDefaultTarget() async throws {
        let response = await BrowserAPIHarness.withAppState { await server.handleScreenshot() }
        #expect(json(response)["ok"] as? Bool == false)
    }

    @Test("screenshot: инъекция кадра и path= даёт ok/base64 и реальную запись файла")
    func screenshotHappyPathWithInjectedCapture() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-shot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let shot = AppWindowCapture.Shot(
            pngData: png, width: 12, height: 8, method: "test-inject",
            windowTitle: "Unit window", pointSize: CGSize(width: 12, height: 8)
        )
        let target = dir.appendingPathComponent("out.png")
        var written: [URL] = []
        AppWindowCapture.captureProvider = { shot }
        AppWindowCapture.writeHandler = { incoming, url in
            written.append(url)
            try incoming.pngData.write(to: url)
        }
        defer {
            AppWindowCapture.captureProvider = nil
            AppWindowCapture.writeHandler = nil
            AppWindowCapture.defaultURLProvider = nil
        }

        let response = await BrowserAPIHarness.withAppState {
            await server.handleScreenshot(query: "path=\(target.path)&mode=fast")
        }
        let payload = json(response)
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["method"] as? String == "test-inject")
        #expect(payload["width"] as? Int == 12)
        #expect(payload["windowTitle"] as? String == "Unit window")
        #expect(payload["path"] as? String == target.path)
        #expect(payload["base64"] as? String == png.base64EncodedString())
        #expect(written == [target])
        #expect(try Data(contentsOf: target) == png)

        let fallback = dir.appendingPathComponent("default.png")
        AppWindowCapture.defaultURLProvider = { fallback }
        let second = await BrowserAPIHarness.withAppState { await server.handleScreenshot() }
        #expect(json(second)["path"] as? String == fallback.path)
        #expect(written.last == fallback)
    }

    @Test("engineBridge: без движка — nil")
    func engineBridgeWithoutEngine() {
        // Процессный EngineStatusCenter.shared переводят в .ready соседние
        // suite'ы — инъецируем честный «движок не готов» вместо гонки.
        server.isEngineReadyForBridge = { false }
        defer { server.isEngineReadyForBridge = nil }
        #expect(server.engineBridge(forProviderID: "web:bapi1") == nil)
        #expect(server.engineBridge(forProviderID: nil, fallbackVendor: "kimi") == nil)
    }

    @Test("refreshModels: без AppState — app not ready")
    func refreshModelsNeedsAppState() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        __myCoderAppState = nil
        let payload = json(await BrowserAPIHarness.withoutAppState { await server.handleRefreshModels(body: body(["providerId": "web:bapi1"])) })
        #expect(payload["error"] as? String == "app not ready")
    }

    @Test("refreshModels: битое тело — providerId required")
    func refreshModelsRequiresProviderID() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleRefreshModels(body: "not-json") })
        #expect(payload["error"] as? String == "providerId required")
    }

    @Test("refreshModels: конфиг не найден — provider not found")
    func refreshModelsProviderNotFound() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleRefreshModels(body: body(["providerId": "web:missing"])) })
        #expect(payload["error"] as? String == "provider not found")
    }

    // MARK: - движок поднят: engineBridge и формы evaluate

    @Test("engineBridge: web:-префикс, fallbackVendor и пустой ID")
    func engineBridgeWithEngine() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        #expect(server.engineBridge(forProviderID: "web:bapi1") != nil)
        #expect(server.engineBridge(forProviderID: "bapi1") != nil)
        #expect(server.engineBridge(forProviderID: nil, fallbackVendor: "kimi") != nil)
        BrowserAPIHarness.seedProviders([])
        #expect(server.engineBridge(forProviderID: nil, fallbackVendor: "kimi") == nil)
        #expect(server.engineBridge(forProviderID: nil, fallbackVendor: nil) == nil)
    }

    @Test("evaluate: без script — ошибка")
    func evaluateRequiresScript() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleEvaluate(body: body(["webview": "web:bapi1"])) })
        #expect(payload["error"] as? String == "script is required")
    }

    @Test("evaluate: словарь / массив / строка / число / null")
    func evaluateResultShapes() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        // webview — ключ провайдера: без него мост не находится (bridge nil).
        let webview = ["webview": "web:bapi1", "script": "x"]

        engine.set(state: ["evaluate": ["a": 1]])
        var payload = json(await BrowserAPIHarness.withAppState { await server.handleEvaluate(body: body(webview)) })
        #expect(payload["a"] as? Int == 1)

        engine.set(state: ["evaluate": [1, 2, 3]])
        payload = json(await BrowserAPIHarness.withAppState { await server.handleEvaluate(body: body(webview)) })
        #expect((payload["result"] as? [Any])?.count == 3)

        engine.set(state: ["evaluate": "hello"])
        payload = json(await BrowserAPIHarness.withAppState { await server.handleEvaluate(body: body(webview)) })
        #expect(payload["result"] as? String == "hello")

        engine.set(state: ["evaluate": 42])
        payload = json(await BrowserAPIHarness.withAppState { await server.handleEvaluate(body: body(webview)) })
        #expect(payload["result"] as? String == "42")

        engine.set(state: ["evaluate": NSNull()])
        payload = json(await BrowserAPIHarness.withAppState { await server.handleEvaluate(body: body(webview)) })
        // JS-null проходит мост как НЕпустое значение: последняя ветка
        // handleEvaluate строку его через "\(result)".
        #expect(payload["result"] as? String == "<null>")
    }

    @Test("harness: start перенастраивает вкладки на свой движок поверх чужого")
    func harnessStartOverridesForeignEngine() async throws {
        let first = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(first)
        first.set(state: ["evaluate": "first"])

        // Чужой движок остаётся живым (isReady == true) — так его оставила бы
        // параллельная suite. Второй start обязан переключить мосты на СВОЙ
        // движок, а не переиспользовать чужой (в полном прогоне тесты уходили
        // в реальный Chromium, 2026-12-02). Harness теперь сериализует
        // движковые эпизоды семафором, поэтому первый движок гасится явно.
        BrowserAPIHarness.stop(first)
        let second = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(second)
        second.set(state: ["evaluate": "second"])

        BrowserAPIHarness.seedProviders([kimiConfig()])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleEvaluate(body: body(["webview": "web:bapi1", "script": "x"]))
        })
        #expect(payload["result"] as? String == "second")

        // Убираем оба движка: stop(second) снимает свой, чужой добиваем по
        // его порту (процесс первого harness больше не отслеживает).
        BrowserAPIHarness.stop(second)
        BrowserProcess.terminateAnyRunningEngine(apiPort: first.port)
        EngineStatusCenter.shared.stop()
        EngineStatusCenter.shared.resetTabConfigurationForTesting()
    }

    @Test("evaluate: без мостка (движок не поднят) — result null")
    func evaluateWithoutEngine() async throws {
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleEvaluate(body: body(["script": "x"])) })
        #expect((payload["result"] as? NSNull) != nil)
    }

    // MARK: - webviews

    @Test("webviews: без AppState — app not ready")
    func webviewsNeedsAppState() async throws {
        __myCoderAppState = nil
        #expect(errorText(await BrowserAPIHarness.withoutAppState { await server.handleWebviews() }) == "app not ready")
    }

    @Test("webviews: зарегистрированный мост отдаёт текущий URL")
    func webviewsListsRegisteredBridge() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        engine.set(state: ["url": "https://kimi.moonshot.cn/chat/42"])
        let key = AntiBrowserTabManager.makeKey(providerID: "bapi1", projectID: "global",
                                                chatID: "provider-default")
        _ = AntiBrowserTabManager.shared.bridge(tabKey: key)
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleWebviews() })
        #expect(payload[key] as? String == "https://kimi.moonshot.cn/chat/42")
    }

    // MARK: - save-session

    @Test("saveSession: guard'ы — app not ready / providerId required / not found")
    func saveSessionGuards() async throws {
        __myCoderAppState = nil
        #expect(errorText(await BrowserAPIHarness.withoutAppState { await server.handleSaveSession(body: "{}") })
                == "app not ready")
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withAppState { await server.handleSaveSession(
            body: body(["providerId": "web:bapi1"])) }) == "provider not found")
        BrowserAPIHarness.seedProviders([kimiConfig()])
        #expect(errorText(await BrowserAPIHarness.withAppState { await server.handleSaveSession(body: "{}") })
                == "providerId required")
    }

    @Test("saveSession: вердикт confirmed — статус и cookieCount")
    func saveSessionConfirmed() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        engine.set(state: [
            "cookies": [["name": "kimi-auth", "value": "t", "domain": ".moonshot.cn"]],
            "text": "Добро пожаловать",
        ])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleSaveSession(body: body(["providerId": "web:bapi1"])) })
        #expect(payload["status"] as? String == "confirmed")
        #expect(payload["cookieCount"] as? Int == 1)
        let stored = WebProviderStore.load().first(where: { $0.id == "bapi1" })
        #expect(stored?.loginConfirmedAt != nil)
    }

    @Test("saveSession: экран входа — сообщение loginWall")
    func saveSessionLoginWall() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        engine.set(state: ["text": "Войдите в систему, чтобы продолжить"])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleSaveSession(body: body(["providerId": "web:bapi1"])) })
        #expect(payload["error"] as? String
                == WebLoginVerificationLogic.message(for: .loginWall))
    }

    @Test("saveSession: пустые cookie — missingAuthCookie")
    func saveSessionMissingAuthCookie() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        engine.set(state: ["cookies": [], "text": "Добро пожаловать"])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleSaveSession(body: body(["providerId": "web:bapi1"])) })
        #expect(payload["error"] as? String
                == WebLoginVerificationLogic.message(for: .missingAuthCookie))
    }

    // MARK: - inspect

    @Test("inspect: guard'ы — app not ready и provider not found")
    func inspectGuards() async throws {
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withoutAppState { await server.handleInspect(body: "{}") })
                == "app not ready")
        #expect(errorText(await BrowserAPIHarness.withAppState { await server.handleInspect(body: "{}") })
                == "provider not found")
    }

    @Test("inspect: страница отдаёт JSON — он и становится результатом")
    func inspectHappyPath() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        engine.set(state: [
            "url": "https://kimi.moonshot.cn/chat",
            "evaluate": #"{"url":"https://kimi.moonshot.cn/chat","title":"Kimi","modelItems":[]}"#,
        ])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleInspect(body: body(["providerId": "bapi1"])) })
        #expect(payload["title"] as? String == "Kimi")
        #expect(payload["modelItems"] is [Any])
    }

    @Test("inspect: evaluate вернул мусор — failed to inspect")
    func inspectGarbageResult() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        // canned-ответ inspect-скрипта переопределён на не-JSON.
        engine.set(state: ["inspect": "not-a-json"])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleInspect(body: body(["providerId": "bapi1"])) })
        #expect(payload["error"] as? String == "failed to inspect")
    }

    // MARK: - discover-models

    @Test("discoverModels: без AppState — app not ready")
    func discoverModelsNeedsAppState() async throws {
        __myCoderAppState = nil
        #expect(errorText(await BrowserAPIHarness.withoutAppState { await server.handleDiscoverModels() }) == "app not ready")
    }

    @Test("discoverModels: kimi-конфиг и модели со «страницы» — сохранение")
    func discoverModelsHappyPath() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        engine.set(state: [
            "evaluate": #"{"models":[{"name":"k2","desc":"fast","checked":true}],"effort":"high"}"#,
        ])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleDiscoverModels() })
        let models = payload["models"] as? [[String: Any]]
        #expect((models?.count ?? 0) == 1)
        let firstName = (models?.first)?["name"] as? String
        #expect(firstName == "k2")
        #expect(payload["effort"] as? String == "high")
        let stored = WebProviderStore.load().first(where: { $0.vendor.id == "kimi" })
        #expect(stored?.discoveredModels.map(\.name) == ["k2"])
    }

    @Test("discoverModels: kimi-конфига нет — ошибка чтения")
    func discoverModelsNoKimiConfig() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([])
        // Моста нет: evaluate не выполняется — читать нечего.
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleDiscoverModels() })
        #expect(payload["error"] as? String == "failed to read models")
    }

    // MARK: - add-account

    @Test("addAccount: guard'ы — app not ready / vendor required / нет конфига")
    func addAccountGuards() async throws {
        __myCoderAppState = nil
        #expect(errorText(await BrowserAPIHarness.withoutAppState { await server.handleAddAccount(
            body: body(["vendor": "kimi"])) }) == "app not ready")
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withAppState { await server.handleAddAccount(
            body: body(["vendor": "nope"])) }).hasPrefix("vendor required"))
        #expect(errorText(await BrowserAPIHarness.withAppState { await server.handleAddAccount(
            body: body(["vendor": "kimi"])) }) == "no existing config for vendor kimi")
    }

    @Test("addAccount: клон конфига с именем «(Account 2)» и сохранением")
    func addAccountHappyPath() async throws {
        BrowserAPIHarness.seedProviders([kimiConfig(id: "bapi1", displayName: "Kimi")])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleAddAccount(body: body(["vendor": "kimi"])) })
        #expect(payload["status"] as? String == "added")
        #expect((payload["name"] as? String ?? "").hasSuffix("(Account 2)"))
        #expect(WebProviderStore.load().count == 2)
    }

    @Test("addAccount: второй добавленный аккаунт нумеруется «(Account 3)»")
    func addAccountNumbering() async throws {
        BrowserAPIHarness.seedProviders([
            kimiConfig(id: "bapi1", displayName: "Kimi"),
            kimiConfig(id: "bapi2", displayName: "Kimi (Account 2)"),
        ])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleAddAccount(body: body(["vendor": "kimi"])) })
        #expect((payload["name"] as? String ?? "").hasSuffix("(Account 3)"))
        #expect(WebProviderStore.load().count == 3)
    }

    // MARK: - refreshModels: полная цепочка discovery

    @Test("refreshModels: цепочка навигация → exists → discovery → сводка")
    func refreshModelsFullChain() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        BrowserAPIHarness.seedProviders([kimiConfig()])
        engine.set(state: [
            "url": "https://kimi.moonshot.cn/chat",
            "text": "Добро пожаловать",
            "evaluate": #"{"models":[{"name":"k2","desc":"fast","checked":true}],"effort":"high"}"#,
        ])
        let payload = json(await BrowserAPIHarness.withAppState { await server.handleRefreshModels(body: body(["providerId": "web:bapi1"])) })
        // Цепочка проходит навигацию, exists-петлю, login-wall, попытки
        // discovery и возвращает сводку (фейк не эмулирует dropdown вложенный
        // DOM — состав моделей в этом тесе не asserted, покрывается
        // детернированными ветками ручек).
        #expect(payload["error"] == nil)
        #expect((payload["message"] as? String ?? "").isEmpty == false)
        #expect(payload["models"] is [Any])
    }
}
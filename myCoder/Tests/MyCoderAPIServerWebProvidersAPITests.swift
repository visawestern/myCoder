import Foundation
import Testing
@testable import myCoder

/// Покрытие debug-ручек `MyCoderAPIServer+WebProviders`: add-vendor (bootstrap
/// и клон), webConfig-разрешение (web:/raw/vendor-name), web-login-check и
/// web-login-status (подключённый/неподключённый), open-login (успех против
/// фейкового движка и падение без него), update-provider-url и set-web-model
/// (guards, неизвестная модель, успех с persist).
///
/// Входы: изолированные defaults + `__myCoderAppState`, фейковый движок для
/// open-login. Выходы: JSON-ответы и состояние `WebProviderStore`.
/// Зависимости: python3, EngineStatusCenter.
///
/// Каждый вызов handler'а идёт через `BrowserAPIHarness.withAppState`:
/// suites одного процесса параллельны, и чужая suite может обнулить глобальный
/// `__myCoderAppState` между нашими вызовами (проверено в чанковом прогоне).
///
/// Это extension ТОГО ЖЕ suite, что и browser-API: `__myCoderAppState` —
/// process-wide глобал, и только эти два файла его трогают. Общий suite
/// гарантирует сериализацию между ними (проверено: флак 2026-11-18).
@MainActor
extension MyCoderAPIServerBrowserAPITests {

    private var server: MyCoderAPIServer { MyCoderAPIServer.shared }

    // MARK: - helpers

    private func kimi(id: String = "p1") -> WebProviderConfig {
        WebProviderConfig(id: id, vendor: .kimi)
    }

    private func kimi(id: String = "p1",
                      models: [String],
                      connected: Bool) -> WebProviderConfig {
        // Имена моделей проходят validator `WebProviderStore.sanitize`
        // (load() отсекает «непохожие на модели» label'ы — "q1" не пройдёт).
        WebProviderConfig(id: id, vendor: .kimi,
                          discoveredModels: models.map { WebProviderModel(name: $0) },
                          loginConfirmedAt: connected ? Date() : nil)
    }

    private func json(_ response: String) -> [String: Any] {
        BrowserAPIHarness.json(response)
    }

    private func errorText(_ response: String) -> String {
        json(response)["error"] as? String ?? ""
    }

    private func body(_ dict: [String: Any]) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: dict)) ?? Data(),
               encoding: .utf8) ?? ""
    }

    // MARK: - add-vendor

    @Test("addVendor: guard'ы — app not ready и vendor required")
    func addVendorGuards() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await server.handleAddVendor(body: body(["vendor": "kimi"]))
        }) == "app not ready")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleAddVendor(body: "{}")
        }) == "vendor required (kimi, qwen, chatgpt, claude)")
    }

    @Test("addVendor: первый конфиг вендора — статус added (новый default)")
    func addVendorFirst() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleAddVendor(body: body(["vendor": "kimi"]))
        })
        #expect(payload["status"] as? String == "added")
        #expect((payload["providerId"] as? String ?? "").hasPrefix("web:"))
        #expect((payload["chatURL"] as? String ?? "").isEmpty == false)
        #expect((payload["action"] as? String ?? "").contains("open-login"))
        #expect(WebProviderStore.load().count == 1)
        #expect(WebProviderStore.load().first?.vendor == .kimi)
    }

    @Test("addVendor: клон существующего — added-clone и (Account 2)")
    func addVendorClone() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleAddVendor(body: body(["vendor": "kimi"]))
        })
        #expect(payload["status"] as? String == "added-clone")
        #expect((payload["name"] as? String ?? "").hasSuffix("(Account 2)"))
        #expect(payload["id"] as? String != "p1")
        #expect(WebProviderStore.load().count == 2)
        // Клон НЕ несёт сессию предыдущего аккаунта.
        let added = WebProviderStore.load().last
        #expect(added?.loginConfirmedAt == nil)
    }

    @Test("addVendor: клон клона нумеруется как (Account 3)")
    func addVendorCloneOfClone() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([
            kimi(id: "p1"),
            WebProviderConfig(id: "p2", vendor: .kimi,
                              displayName: "Kimi (Account 2)"),
        ])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleAddVendor(body: body(["vendor": "kimi"]))
        })
        #expect((payload["name"] as? String ?? "").hasSuffix("(Account 3)"))
        #expect(WebProviderStore.load().count == 3)
    }

    // MARK: - webConfig resolution

    @Test("webConfig: web:-префикс, raw id и vendor-fallback")
    func webConfigResolution() throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        #expect(server.webConfig(for: "web:p1")?.id == "p1")
        #expect(server.webConfig(for: "p1")?.id == "p1")
        #expect(server.webConfig(for: "kimi")?.id == "p1")
        #expect(server.webConfig(for: "web:nope") == nil)
        #expect(server.webConfig(for: "qwen") == nil)
    }

    // MARK: - web-login-check

    @Test("webLoginCheck: guard'ы — app not ready / providerId / not found")
    func webLoginCheckGuards() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await server.handleWebLoginCheck(body: body(["providerId": "web:p1"]))
        }) == "app not ready")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleWebLoginCheck(body: "{}")
        }) == "providerId required")
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleWebLoginCheck(body: body(["providerId": "web:ghost"]))
        })
        #expect(payload["error"] as? String == "web provider not found")
        #expect(payload["providerId"] as? String == "web:ghost")
    }

    @Test("webLoginCheck: неподключённый конфиг — action с open-login")
    func webLoginCheckDisconnected() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1", models: ["k2"], connected: false)])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleWebLoginCheck(body: body(["providerId": "p1"]))
        })
        #expect(payload["connected"] as? Bool == false)
        #expect(payload["configured"] as? Bool == true)
        #expect((payload["action"] as? String ?? "").contains("open-login"))
        #expect(payload["loginConfirmedAt"] is NSNull)
    }

    @Test("webLoginCheck: подключённый конфиг — ready, модели и отметка входа")
    func webLoginCheckConnected() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1", models: ["k2"], connected: true)])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleWebLoginCheck(body: body(["providerId": "web:p1"]))
        })
        #expect(payload["connected"] as? Bool == true)
        #expect(payload["action"] as? String == "ready")
        #expect(payload["vendor"] as? String == "kimi")
        #expect((payload["models"] as? [String]) == ["k2"])
        #expect((payload["loginConfirmedAt"] as? String ?? "").isEmpty == false)
    }

    @Test("webLoginCheck: разрешение по имени вендора")
    func webLoginCheckVendorFallback() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleWebLoginCheck(body: body(["providerId": "kimi"]))
        })
        #expect(payload["error"] == nil)
        #expect(payload["providerId"] as? String == "web:p1")
    }

    // MARK: - web-login-status

    @Test("webLoginStatus: guard и пустое хранилище")
    func webLoginStatusEmpty() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await server.handleWebLoginStatus()
        }) == "app not ready")
        #expect((json(await BrowserAPIHarness.withAppState {
            await server.handleWebLoginStatus()
        })["providers"] as? [Any])?.isEmpty == true)
    }

    @Test("webLoginStatus: агрегация по конфигам с modelCount")
    func webLoginStatusAggregate() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([
            kimi(id: "p1", models: ["k2", "k3"], connected: true),
            kimi(id: "p2", models: ["k5"], connected: false),
        ])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleWebLoginStatus()
        })
        let providers = payload["providers"] as? [[String: Any]] ?? []
        #expect(providers.count == 2)
        let first = providers.first { ($0["providerId"] as? String) == "web:p1" }
        #expect(first?["connected"] as? Bool == true)
        #expect(first?["modelCount"] as? Int == 2)
        let second = providers.first { ($0["providerId"] as? String) == "web:p2" }
        #expect(second?["connected"] as? Bool == false)
        #expect(second?["modelCount"] as? Int == 1)
    }

    // MARK: - open-login

    /// Фейковый bootstrap, который НИКОГДА не поднимает движок: без него мост
    /// лениво дёргает `EngineStatusCenter.start()`, а тот на машине с живым
    /// AntiBrowser на 5390 переиспользует ЧУЖОЙ движок (isOwnedProcessAlive) —
    /// тест уходил бы в реальный браузер (проверено живьём 2026-11-17).
    private struct NoStartBootstrap: EngineBootstrapping {
        var isReady: Bool = false
        func start() async {}
    }

    @Test("openLogin: guard'ы — app not ready / providerId / not found")
    func openLoginGuards() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await server.handleOpenLogin(body: body(["providerId": "web:p1"]))
        }) == "app not ready")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleOpenLogin(body: "{}")
        }) == "providerId required")
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleOpenLogin(body: body(["providerId": "web:ghost"]))
        }) == "web provider not found")
    }

    @Test("openLogin: движок поднят — статус opened с URL")
    func openLoginSuccess() async throws {
        let engine = try FakeAPIServerEngine.makeEngine()
        await BrowserAPIHarness.start(engine)
        defer { BrowserAPIHarness.stop(engine) }
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleOpenLogin(body: body(["providerId": "web:p1"]))
        })
        #expect(payload["status"] as? String == "opened")
        #expect((payload["url"] as? String ?? "").isEmpty == false)
        #expect((payload["note"] as? String ?? "").contains("save-session"))
    }

    @Test("openLogin: без движка мост молчит — failed to open login page")
    func openLoginNoEngine() async throws {
        // Глобальный движок трогаем без harness.start — тот же лок, что у
        // движковых эпизодов соседних suite'ов, иначе параллельный старт
        // чужого фейка перенастроит мосты посреди этого теста.
        await BrowserAPIHarness.acquireEngineLock()
        defer { BrowserAPIHarness.releaseEngineLock() }
        let key = AntiBrowserTabManager.makeKey(providerID: "p1", projectID: "global",
                                                chatID: "provider-login")
        let bridge = AntiBrowserTabManager.shared.bridge(tabKey: key)
        // Мёртвый порт: на машине пользователя 5390 может занимать живой
        // AntiBrowser — без перенастройки мост ходил бы в реальный браузер.
        let deadPort = try FakeAPIServerEngine.freePort()
        let scratchProfile = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-api-dead-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratchProfile,
                                                withIntermediateDirectories: true)
        bridge.configure(apiPort: deadPort, profileDir: scratchProfile)
        bridge.engineBootstrap = NoStartBootstrap()
        defer {
            AntiBrowserTabManager.shared.release(key: key)
            try? FileManager.default.removeItem(at: scratchProfile)
        }

        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleOpenLogin(body: body(["providerId": "web:p1"]))
        })
        #expect(payload["error"] as? String == "failed to open login page")
    }

    // MARK: - update-provider-url

    @Test("updateProviderURL: guard'ы — app not ready / поля / not found")
    func updateProviderURLGuards() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await server.handleUpdateProviderURL(
                body: body(["providerId": "web:p1", "chatURL": "https://x"]))
        }) == "app not ready")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleUpdateProviderURL(body: "{}")
        }) == "providerId and chatURL required")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleUpdateProviderURL(
                body: body(["providerId": "p1", "chatURL": ""]))
        }) == "providerId and chatURL required")
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleUpdateProviderURL(
                body: body(["providerId": "web:ghost", "chatURL": "https://x"]))
        }) == "web provider not found")
    }

    @Test("updateProviderURL: URL обновляется и переживает перезагрузку")
    func updateProviderURLHappy() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleUpdateProviderURL(
                body: body(["providerId": "web:p1", "chatURL": "https://kimi.ai/chat"]))
        })
        #expect(payload["status"] as? String == "updated")
        #expect(payload["chatURL"] as? String == "https://kimi.ai/chat")
        #expect(payload["vendor"] as? String == "kimi")
        #expect(WebProviderStore.load().first(where: { $0.id == "p1" })?.chatURL
                == "https://kimi.ai/chat")
    }

    // MARK: - set-web-model

    @Test("setWebModel: guard'ы — app not ready / поля / not found")
    func setWebModelGuards() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([])
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await server.handleSetWebModel(
                body: body(["providerId": "web:p1", "model": "k2"]))
        }) == "app not ready")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleSetWebModel(body: "{}")
        }) == "providerId and model required")
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleSetWebModel(
                body: body(["providerId": "p1", "model": "   "]))
        }) == "providerId and model required")
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1")])
        #expect(errorText(await BrowserAPIHarness.withAppState {
            await server.handleSetWebModel(
                body: body(["providerId": "web:ghost", "model": "k2"]))
        }) == "web provider not found")
    }

    @Test("setWebModel: модель не из списка — ошибка со списком моделей")
    func setWebModelUnknown() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1", models: ["k2"], connected: true)])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleSetWebModel(
                body: body(["providerId": "web:p1", "model": "k-unknown"]))
        })
        #expect(payload["error"] as? String == "model not in provider list")
        #expect(payload["model"] as? String == "k-unknown")
        #expect((payload["models"] as? [String]) == ["k2"])
    }

    @Test("setWebModel: известная модель — updated и persist")
    func setWebModelHappy() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([kimi(id: "p1", models: ["k2"], connected: true)])
        let payload = json(await BrowserAPIHarness.withAppState {
            await server.handleSetWebModel(
                body: body(["providerId": "web:p1", "model": " k2 "]))
        })
        #expect(payload["status"] as? String == "updated")
        #expect(payload["selectedModel"] as? String == "k2")
        #expect(WebProviderStore.load().first(where: { $0.id == "p1" })?.selectedModel
                == "k2")
    }
}
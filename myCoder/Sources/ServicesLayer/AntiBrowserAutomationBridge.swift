import CoreFoundation
import Synchronization
import Foundation
import MyCoderCore
import MyCoderStorage

/// `BrowserAutomationBridge` implementation driving the AntiBrowser fork
/// **исключительно через его REST API** (порт 5390): действия — `/act/*`
/// (человеко-подобный ввод), страничные операции — `/tabs`, `/page/*`,
/// `/cookies/*`. Никакого CDP/WebSocket на клиенте нет.
///
/// Модель вкладок: каждый чат имеет свой ключ (`tab_key`); браузер создаёт
/// вкладку на ключ при первом обращении и переиспользует её при повторном.
package final class AntiBrowserAutomationBridge: BrowserAutomationBridge {
    /// Ключ вкладки чата в движке (`tab_key`); читается кастом для диагностики.
    package let tabKey: String
    private struct Lifetime {
        var closing = false
        var creationRequests = 0
        var drained: CheckedContinuation<Void, Never>?
    }
    private let lifetime = Mutex(Lifetime())
    let scrollRemainder = Mutex(BrowserScrollRemainder())

    /// True once close has excluded new requests for this bridge instance.
    var isRetiredForScroll: Bool { lifetime.withLock { $0.closing } }

    /// - Input: none.
    /// - Output: successful retirement or an engine error.
    /// - What: blocks stale page recovery, drains outstanding tab creation and closes this key only.
    /// - Dependencies: AntiBrowser REST, lifetime.
    package func closeTab() async throws {
        let acquired = lifetime.withLock { state in
            guard !state.closing else { return false }
            state.closing = true
            return true
        }
        guard acquired else { throw CancellationError() }
        resetScrollRemainder()
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let ready = lifetime.withLock { state in
                guard state.creationRequests > 0 else { return true }
                state.drained = waiter
                return false
            }
            if ready { waiter.resume() }
        }
        do {
            let result = try await post("/tabs/close", ["tab_key": tabKey])
            guard acknowledged(result["ok"]) else { throw error(14, "Tab close failed") }
        } catch {
            if Self.apiFailure(of: error)?.isMissingTab == true { return }
            lifetime.withLock { $0.closing = false }
            throw error
        }
    }

    private struct EndpointConfiguration {
        let port: Int
        let profileDir: URL?
        var token: String
        var epoch = UUID()

        var connection: BrowserInputConnection {
            BrowserInputConnection(baseURL: "http://127.0.0.1:\(port)", token: token, epoch: epoch)
        }
    }
    private let endpoint: Mutex<EndpointConfiguration>
    /// Последний адрес, на который вкладка успешно ушла. Если движок
    /// перезапустился и вкладка пропала, она создаётся заново сразу на нём —
    /// каст и чат продолжают показывать ту же страницу, а не пустую.
    private var lastNavigatedURL: String?
    /// Источник запуска движка (инъекция для тестов). Nil-override означает
    /// явное отключение запуска; если свойство не менялось — используется
    /// `EngineStatusCenter.shared` на MainActor.
    private var usesDefaultBootstrap = true
    package var engineBootstrap: EngineBootstrapping? {
        didSet { usesDefaultBootstrap = false }
    }

    package init(tabKey: String,
         apiPort: Int = 5390,
         profileDir: URL? = nil) {
        self.tabKey = tabKey
        self.endpoint = Mutex(EndpointConfiguration(port: apiPort, profileDir: profileDir,
                                                    token: Self.readToken(profileDir: profileDir)))
    }

    /// Обновляет адрес/профиль после старта движка: мост мог быть создан
    /// раньше готовности (например, экран входа открыли при запуске), и
    /// тогда токен был пустым — все запросы получали 401.
    /// - Input: порт API и каталог профиля.
    /// - Output: none (обновляет stored-свойства моста).
    /// - What: переконфигурация адреса/профиля живого моста.
    /// - Dependencies: none.
    package func configure(apiPort: Int, profileDir: URL) {
        let updated = EndpointConfiguration(port: apiPort, profileDir: profileDir,
                                            token: Self.readToken(profileDir: profileDir))
        endpoint.withLock { current in
            current = updated
            resetScrollRemainder()
        }
    }

    // MARK: - Ошибки

    /// - Input: код и текст ошибки.
    /// - Output: `NSError` домена `AntiBrowserBridge`.
    /// - What: единый вид ошибок моста.
    /// - Dependencies: нет.
    func error(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "AntiBrowserBridge", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// - Input: the JSON value of a REST acknowledgement's ok field.
    /// - Output: true only for the JSON boolean true, not a number or string.
    /// - What: validates acknowledgements without Swift NSNumber coercion.
    /// - Dependencies: CoreFoundation, NSNumber.
    private func acknowledged(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }

    // MARK: - Токен

    /// - Input: каталог профиля движка или nil.
    /// - Output: токен API из `Local State` или пустая строка.
    /// - What: читает `antibrowser.agent_api.token`; без профиля и при ошибке — пусто.
    /// - Dependencies: `JSONSerialization`.
    private static func readToken(profileDir: URL?) -> String {
        guard let profileDir else { return "" }
        let statePath = profileDir.appendingPathComponent("Local State")
        guard let data = try? Data(contentsOf: statePath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ab = json["antibrowser"] as? [String: Any],
              let api = ab["agent_api"] as? [String: Any],
              let token = api["token"] as? String else {
            return ""
        }
        return token
    }

    // MARK: - REST

    var browserConnection: BrowserInputConnection {
        withBrowserConnection { $0 }
    }

    /// - Input: one synchronous connection observation.
    /// - Output: its result paired with the exact configuration epoch.
    /// - What: permits wheel accumulation to bracket its own state with the configuration.
    /// - Dependencies: endpoint.
    func withBrowserConnection<T>(_ operation: (BrowserInputConnection) throws -> T) rethrows -> T {
        try endpoint.withLock { current in try operation(current.connection) }
    }

    /// - Input: none.
    /// - Output: cancellation if the task or exact bridge was retired.
    /// - What: prevents stale input from reaching a tab after its owner closes it.
    /// - Dependencies: lifetime, Task.
    func checkBrowserInputLifetime() throws {
        try Task.checkCancellation()
        guard !lifetime.withLock({ $0.closing }) else { throw CancellationError() }
    }

    /// - Input: путь ручки, тело JSON и метод HTTP.
    /// - Output: ответ движка словарём; бросает ошибку 10 без ответа и отказ API на статус не 200.
    /// - What: один HTTP-запрос к локальному API с токеном в заголовке.
    /// - Dependencies: `URLSession`, `apiBase`, `apiToken`, `apiError`.
    func request(_ path: String, body: [String: Any]?, method: String = "POST",
                 connection: BrowserInputConnection? = nil,
                 session: URLSession = .shared) async throws -> [String: Any] {
        let endpoint = connection ?? browserConnection
        guard let url = URL(string: "\(endpoint.baseURL)\(path)") else {
            throw error(10, "Invalid local browser API URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !endpoint.token.isEmpty {
            request.setValue(endpoint.token, forHTTPHeaderField: "X-AntiBrowser-Token")
        }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let owner = CapturedBrowserRESTScope.active(for: ObjectIdentifier(self))
        // A captured localhost API operation cannot silently follow a second
        // physical route inside URLSession. The existing direct input session
        // already rejects every redirect; legacy unbound callers keep theirs.
        let physicalSession = owner == nil ? session : browserRESTNoRedirectSession
        try await requireCurrentRESTOwner(owner, endpoint: endpoint)
        let received: (Data, URLResponse)
        do {
            received = try await physicalSession.data(for: request)
        } catch {
            // Cancellation must win over a stale HTTP error/recovery decision.
            try await requireCurrentRESTOwner(owner, endpoint: endpoint)
            throw error
        }
        try await requireCurrentRESTOwner(owner, endpoint: endpoint)
        let (data, response) = received
        guard let http = response as? HTTPURLResponse else {
            throw error(10, "API без ответа: \(endpoint.baseURL)\(path)")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard http.statusCode == 200, let json else {
            throw apiError(AntiBrowserAPIFailure(status: http.statusCode, body: data))
        }
        return json
    }

    /// - Input: this invocation's optional captured owner and exact HTTP connection.
    /// - Output: cancellation on owner loss or endpoint reconfiguration.
    /// - What: rechecks the endpoint after the owner await without retargeting a request.
    /// - Dependencies: CapturedBrowserRESTScope, browserConnection.
    private func requireCurrentRESTOwner(_ owner: CapturedBrowserRESTScope?,
                                         endpoint: BrowserInputConnection) async throws {
        guard let owner else { return }
        try await owner.requireCurrent()
        guard browserConnection == endpoint else {
            _ = owner.fence.refuse(.cancelled)
            throw CancellationError()
        }
    }

    /// - Input: разобранный отказ API.
    /// - Output: ошибка моста (домен и код 11 прежние); сам отказ лежит в
    ///   `userInfo`, чтобы вызывающий мог отличить восстановимый случай.
    /// - What: упаковка `AntiBrowserAPIFailure` в `NSError`.
    /// - Dependencies: `AntiBrowserAPIFailure`.
    private func apiError(_ failure: AntiBrowserAPIFailure) -> NSError {
        NSError(domain: "AntiBrowserBridge", code: 11, userInfo: [
            NSLocalizedDescriptionKey: failure.description,
            AntiBrowserAPIFailure.userInfoKey: failure
        ])
    }

    /// - Input: любая ошибка запроса.
    /// - Output: отказ API или nil для сетевых и прочих ошибок.
    /// - What: обратное к `apiError`.
    /// - Dependencies: `AntiBrowserAPIFailure`.
    package static func apiFailure(of error: Error) -> AntiBrowserAPIFailure? {
        (error as NSError).userInfo[AntiBrowserAPIFailure.userInfoKey] as? AntiBrowserAPIFailure
    }

    /// - Input: путь ручки и тело JSON.
    /// - Output: ответ движка словарём.
    /// - What: POST с ленивым стартом движка. На 401/403 токен один раз
    ///   перечитывается из профиля: перезапущенный движок пишет в `Local
    ///   State` новый, а живой мост держал старый и получал отказ вечно.
    /// - Dependencies: `ensureEngineStartedIfNeeded`, `request`, `readToken`.
    func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        if path.hasPrefix("/act/") {
            try await activeInput(path, body)
            return ["ok": true]
        }
        try Task.checkCancellation()
        let owner = CapturedBrowserRESTScope.active(for: ObjectIdentifier(self))
        try await owner?.requireCurrent()
        await ensureEngineStartedIfNeeded()
        try await owner?.requireCurrent()
        return try await withBrowserRequestPermit {
            try await requireConfiguredBrowserEndpoint()
            let connection = browserConnection
            do {
                return try await request(path, body: body, connection: connection)
            } catch let caught {
                try await owner?.requireCurrent()
                guard Self.apiFailure(of: caught)?.isUnauthorized == true,
                      let refreshed = reloadTokenFromProfile(after: connection) else {
                    throw caught
                }
                try Task.checkCancellation()
                guard browserConnection == refreshed else { throw CancellationError() }
                return try await request(path, body: body, connection: refreshed)
            }
        }
    }

    /// - Input: none.
    /// - Output: throws if a configured production endpoint is not ready.
    /// - What: checks readiness without launching or retargeting the browser.
    /// - Dependencies: EngineStatusCenter, TestRunDetector.
    func requireConfiguredBrowserEndpoint() async throws {
        if usesDefaultBootstrap, endpoint.withLock({ $0.profileDir != nil }), !TestRunDetector.isRunningTests {
            guard await EngineStatusCenter.shared.acceptsRequests, !browserConnection.token.isEmpty else {
                throw error(15, "Browser session is not ready")
            }
        }
    }

    /// - Input: the exact connection that received an authorization failure.
    /// - Output: a replacement connection only if a different token is present.
    /// - What: invalidates queued input even if reading the rotated token fails.
    /// - Dependencies: endpoint, readToken, resetScrollRemainder.
    private func reloadTokenFromProfile(after rejected: BrowserInputConnection) -> BrowserInputConnection? {
        let profileDir = endpoint.withLock { $0.profileDir }
        let fresh = Self.readToken(profileDir: profileDir)
        return endpoint.withLock { current in
            guard current.connection == rejected else { return nil }
            current.epoch = UUID()
            resetScrollRemainder()
            guard !fresh.isEmpty, fresh != current.token else { return nil }
            current.token = fresh
            return current.connection
        }
    }

    /// - Input: the exact unauthorized input connection.
    /// - Output: none.
    /// - What: rejects queued input without refreshing or replaying physical input.
    /// - Dependencies: endpoint, resetScrollRemainder.
    func invalidateBrowserInputConnection(_ rejected: BrowserInputConnection) {
        endpoint.withLock { current in
            guard current.connection == rejected else { return }
            current.epoch = UUID()
            resetScrollRemainder()
        }
    }

    /// Ленивый старт движка: первый реальный REST-запрос через мост сам
    /// поднимает браузер (веб-чат, вход в провайдер, спецпоиск). В
    /// юнит-тестах без профиля (profileDir == nil) ничего не запускаем.
    /// - Input: нет
    /// - Output: нет
    /// - What: Ленивый старт движка: первый реальный REST-запрос через мост сам поднимает браузер (веб-чат, вход в провайдер, спецпоиск). В юнит-тестах без профиля (profileDir == nil) ничего не запускаем.
    /// - Dependencies: `EngineBootstrapping`, `TestRunDetector.isRunningTests`, `EngineStatusCenter.shared`
    package func ensureEngineStartedIfNeeded() async {
        guard endpoint.withLock({ $0.profileDir != nil }) else { return }
        let bootstrap: EngineBootstrapping?
        if usesDefaultBootstrap {
            // Под тест-раннером глобальный движок поднимает только harness:
            // ленивый старт через мост уводил бы все мосты в реальный
            // AntiBrowser соседних suite'ов (флаки полного прогона).
            if TestRunDetector.isRunningTests {
                let ready = await MainActor.run { EngineStatusCenter.shared.isReady }
                guard ready else { return }
            }
            bootstrap = await MainActor.run { EngineStatusCenter.shared }
        } else {
            bootstrap = engineBootstrap
        }
        guard let bootstrap else { return }
        let isReady = await MainActor.run { bootstrap.isReady }
        if browserConnection.token.isEmpty || !isReady {
            let owner = CapturedBrowserRESTScope.active(for: ObjectIdentifier(self))
            if let owner, await owner.fence.currentSubstepRefusal() != nil { return }
            await bootstrap.start()
            if let owner, await owner.fence.currentSubstepRefusal() != nil { return }
            let profile = endpoint.withLock { ($0.connection, $0.profileDir) }
            let fresh = Self.readToken(profileDir: profile.1)
            endpoint.withLock { current in
                guard current.connection == profile.0, current.token != fresh else { return }
                current.token = fresh
                current.epoch = UUID()
                resetScrollRemainder()
            }
        }
    }

    /// - Input: none.
    /// - Output: one in-flight reservation, or cancellation for a retired bridge.
    /// - What: accounts for every REST request that may create the keyed tab.
    /// - Dependencies: lifetime, closeTab.
    private func beginTabCreationRequest() throws {
        try Task.checkCancellation()
        try lifetime.withLock { state in
            guard !state.closing else { throw CancellationError() }
            state.creationRequests += 1
        }
    }

    /// - Input: none.
    /// - Output: cancellation if the task or this bridge has been retired.
    /// - What: rechecks after suspension before recovery or readiness success.
    /// - Dependencies: lifetime, Task.
    private func requireOpenTabRequest() throws {
        try Task.checkCancellation()
        guard !lifetime.withLock({ $0.closing }) else { throw CancellationError() }
    }

    /// - Input: one previously acquired request reservation.
    /// - Output: wakes the pending close after the last request drains.
    /// - What: ends tracking before the engine is asked to close the key.
    /// - Dependencies: lifetime, closeTab.
    private func finishTabCreationRequest() {
        let waiter = lifetime.withLock { state -> CheckedContinuation<Void, Never>? in
            state.creationRequests -= 1
            guard state.creationRequests == 0 else { return nil }
            defer { state.drained = nil }
            return state.drained
        }
        waiter?.resume()
    }

    /// - Input: optional start URL for explicit recovery after no_tab.
    /// - Output: success, or an error when the engine could not open the tab.
    /// - What: POST /tabs only for bounded recovery, not before normal navigation.
    /// - Dependencies: post, lifetime.
    private func ensureTab(url: String? = nil) async throws {
        try beginTabCreationRequest()
        defer { finishTabCreationRequest() }
        var body: [String: Any] = ["tab_key": tabKey]
        if let url {
            body["url"] = url
        }
        let result = try await post("/tabs", body)
        guard acknowledged(result["ok"]) else {
            throw error(2, "Не удалось подготовить вкладку браузера")
        }
    }

    /// - Input: имя страничной ручки и дополнительные поля тела.
    /// - Output: ответ движка словарём.
    /// - What: POST /page/<ручка> с tab_key. Если движок ответил «вкладки
    ///   нет» (перезапуск движка, закрытая вкладка), вкладка создаётся заново
    ///   на последнем адресе и запрос повторяется один раз. Раньше каст после
    ///   перезапуска движка получал `no_tab` на каждый кадр и оставался пустым.
    /// - Dependencies: `post`, `ensureTab`.
    func page(_ name: String, _ extra: [String: Any] = [:]) async throws -> [String: Any] {
        // These endpoints can create a tab in the existing engine even
        // without a separate POST /tabs. Drain them before closing the key.
        let canCreateTab = name == "navigate" || name == "state" || name == "screenshot"
        if canCreateTab { try beginTabCreationRequest() }
        defer { if canCreateTab { finishTabCreationRequest() } }
        try requireOpenTabRequest()
        var body = extra
        body["tab_key"] = tabKey
        do {
            return try await post("/page/\(name)", body)
        } catch let caught {
            guard Self.apiFailure(of: caught)?.isMissingTab == true else { throw caught }
            try requireOpenTabRequest()
            try await ensureTab(url: name == "navigate" ? nil : lastNavigatedURL ?? "about:blank")
            try requireOpenTabRequest()
            return try await post("/page/\(name)", body)
        }
    }

    /// Значение `result` из /page/evaluate.
    // Internal (не private): extension в AntiBrowserAutomationBridge+Reads.swift
    // вызывает его же для readText/fingerprint.
    /// - Input: текст скрипта JavaScript.
    /// - Output: значение `result` из ответа; бросает ошибку 5, если скрипт упал.
    /// - What: `/page/evaluate` во вкладке чата.
    /// - Dependencies: `page`.
    package func evaluate(_ script: String) async throws -> Any? {
        let result = try await page("evaluate", ["script": script])
        if let errorValue = result["error"] {
            let text = (errorValue as? [String: Any])?["message"] as? String
                ?? "исключение"
            throw error(5, "JS: \(text)")
        }
        return result["result"]
    }

    // MARK: - BrowserAutomationBridge

    /// - Input: адрес страницы.
    /// - Output: нет; бросает ошибку 13, если переход не удался или документ не готов за 15 с.
    /// - What: переходит во вкладке, запоминает адрес и ждёт `readyState == complete`.
    /// - Dependencies: `page`.
    package func navigate(to url: String) async throws {
        // The engine's /page/navigate already creates and loads this key.
        // POST /tabs with the same URL first would load it twice.
        let result = try await page("navigate", ["url": url])
        try requireOpenTabRequest()
        guard acknowledged(result["ok"]) else {
            throw error(13, "Навигация не удалась на \(url)")
        }
        lastNavigatedURL = url
        // Ждём готовности документа (до 15 с).
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try requireOpenTabRequest()
            let state: [String: Any]?
            do {
                state = try await page("state")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A transient readiness failure is retried only until the deadline.
                state = nil
            }
            try requireOpenTabRequest()
            if state?["ready"] as? String == "complete" { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw error(13, "Таймаут навигации на \(url)")
    }

}

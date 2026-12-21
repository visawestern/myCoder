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
        var creating = 0
        var drained: CheckedContinuation<Void, Never>?
    }
    private let lifetime = Mutex(Lifetime())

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
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let ready = lifetime.withLock { state in
                guard state.creating > 0 else { return true }
                state.drained = waiter
                return false
            }
            if ready { waiter.resume() }
        }
        do {
            let result = try await post("/tabs/close", ["tab_key": tabKey])
            guard result["ok"] as? Bool == true else { throw error(14, "Tab close failed") }
        } catch {
            if Self.apiFailure(of: error)?.isMissingTab == true { return }
            lifetime.withLock { $0.closing = false }
            throw error
        }
    }

    private var apiPort: Int
    private var profileDir: URL?
    private var apiToken: String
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
        self.apiPort = apiPort
        self.profileDir = profileDir
        self.apiToken = Self.readToken(profileDir: profileDir)
    }

    /// Обновляет адрес/профиль после старта движка: мост мог быть создан
    /// раньше готовности (например, экран входа открыли при запуске), и
    /// тогда токен был пустым — все запросы получали 401.
    /// - Input: порт API и каталог профиля.
    /// - Output: none (обновляет stored-свойства моста).
    /// - What: переконфигурация адреса/профиля живого моста.
    /// - Dependencies: none.
    package func configure(apiPort: Int, profileDir: URL) {
        self.apiPort = apiPort
        self.profileDir = profileDir
        self.apiToken = Self.readToken(profileDir: profileDir)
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

    private var apiBase: String {
        "http://127.0.0.1:\(apiPort)"
    }

    /// - Input: путь ручки, тело JSON и метод HTTP.
    /// - Output: ответ движка словарём; бросает ошибку 10 без ответа и отказ API на статус не 200.
    /// - What: один HTTP-запрос к локальному API с токеном в заголовке.
    /// - Dependencies: `URLSession`, `apiBase`, `apiToken`, `apiError`.
    private func request(_ path: String,
                         body: [String: Any]?,
                         method: String = "POST") async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "\(apiBase)\(path)")!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiToken.isEmpty {
            request.setValue(apiToken, forHTTPHeaderField: "X-AntiBrowser-Token")
        }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw error(10, "API без ответа: \(apiBase)\(path)")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard http.statusCode == 200, let json else {
            throw apiError(AntiBrowserAPIFailure(status: http.statusCode, body: data))
        }
        return json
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
        await ensureEngineStartedIfNeeded()
        if usesDefaultBootstrap, profileDir != nil, !TestRunDetector.isRunningTests {
            guard await EngineStatusCenter.shared.acceptsRequests, !apiToken.isEmpty else {
                throw error(15, "Browser session is not ready")
            }
        }
        do {
            return try await request(path, body: body)
        } catch let caught {
            guard Self.apiFailure(of: caught)?.isUnauthorized == true,
                  reloadTokenFromProfile() else {
                throw caught
            }
            return try await request(path, body: body)
        }
    }

    /// - Input: нет.
    /// - Output: true, если в профиле лежит другой непустой токен.
    /// - What: перечитывает токен `Local State`; повтор запроса имеет смысл
    ///   только при смене токена.
    /// - Dependencies: `readToken`.
    private func reloadTokenFromProfile() -> Bool {
        let fresh = Self.readToken(profileDir: profileDir)
        guard !fresh.isEmpty, fresh != apiToken else { return false }
        apiToken = fresh
        return true
    }

    /// Ленивый старт движка: первый реальный REST-запрос через мост сам
    /// поднимает браузер (веб-чат, вход в провайдер, спецпоиск). В
    /// юнит-тестах без профиля (profileDir == nil) ничего не запускаем.
    /// - Input: нет
    /// - Output: нет
    /// - What: Ленивый старт движка: первый реальный REST-запрос через мост сам поднимает браузер (веб-чат, вход в провайдер, спецпоиск). В юнит-тестах без профиля (profileDir == nil) ничего не запускаем.
    /// - Dependencies: `EngineBootstrapping`, `TestRunDetector.isRunningTests`, `EngineStatusCenter.shared`
    package func ensureEngineStartedIfNeeded() async {
        guard profileDir != nil else { return }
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
        if apiToken.isEmpty || !isReady {
            await bootstrap.start()
            if let profileDir {
                apiToken = Self.readToken(profileDir: profileDir)
            }
        }
    }

    /// - Input: необязательный стартовый адрес вкладки.
    /// - Output: нет; бросает, если движок не подготовил вкладку.
    /// - What: убеждается, что вкладка чата существует (создаёт при необходимости).
    /// - Dependencies: `post`.
    private func ensureTab(url: String? = nil) async throws {
        try lifetime.withLock { state in
            guard !state.closing else { throw CancellationError() }
            state.creating += 1
        }
        defer {
            let waiter = lifetime.withLock { state -> CheckedContinuation<Void, Never>? in
                state.creating -= 1
                guard state.creating == 0 else { return nil }
                defer { state.drained = nil }
                return state.drained
            }
            waiter?.resume()
        }
        var body: [String: Any] = ["tab_key": tabKey]
        if let url {
            body["url"] = url
        }
        let result = try await post("/tabs", body)
        guard (result["ok"] as? Bool) == true else {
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
        var body: [String: Any] = ["tab_key": tabKey]
        guard !lifetime.withLock({ $0.closing }) else { throw CancellationError() }
        for (k, v) in extra { body[k] = v }
        do {
            return try await post("/page/\(name)", body)
        } catch let caught {
            guard Self.apiFailure(of: caught)?.isMissingTab == true else { throw caught }
            try await ensureTab(url: name == "navigate" ? nil : lastNavigatedURL ?? "about:blank")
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

    /// Центр видимого элемента по селектору (viewport-координаты).
    /// - Input: `selector` — String
    /// - Output: (x: Double, y: Double)
    /// - What: Центр видимого элемента по селектору (viewport-координаты).
    /// - Dependencies: `WebJSString.encode`
    private func rect(of selector: String) async throws -> (x: Double, y: Double) {
        let script = """
        (() => {
          const el = document.querySelector(\(WebJSString.encode(selector)));
          if (!el) return null;
          const r = el.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return null;
          return {x: r.left + r.width / 2, y: r.top + r.height / 2};
        })()
        """
        guard let value = try await evaluate(script) as? [String: Any],
              let x = value["x"] as? Double,
              let y = value["y"] as? Double else {
            throw error(12, "Элемент не найден: \(selector)")
        }
        return (x, y)
    }

    // MARK: - BrowserAutomationBridge

    /// - Input: адрес страницы.
    /// - Output: нет; бросает ошибку 13, если переход не удался или документ не готов за 15 с.
    /// - What: переходит во вкладке, запоминает адрес и ждёт `readyState == complete`.
    /// - Dependencies: `ensureTab`, `page`.
    package func navigate(to url: String) async throws {
        try await ensureTab(url: url)
        let result = try await page("navigate", ["url": url])
        guard (result["ok"] as? Bool) == true else {
            throw error(13, "Навигация не удалась на \(url)")
        }
        lastNavigatedURL = url
        // Ждём готовности документа (до 15 с).
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let state = try? await page("state"),
               (state["ready"] as? String) == "complete" {
                return
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw error(13, "Таймаут навигации на \(url)")
    }

    /// Ввод текста в СФОКУСИРОВАННЫЙ элемент страницы (каст: клавиатура).
    /// - Input: `text` — String
    /// - Output: нет
    /// - What: Ввод текста в СФОКУСИРОВАННЫЙ элемент страницы (каст: клавиатура).
    /// - Dependencies: нет
    package func typeTextGlobal(_ text: String) async throws {
        _ = try await post("/act/type", ["text": text])
    }

    /// Одно нажатие клавиши (каст: спецклавиши и Enter).
    /// - Input: `key` — String
    /// - Output: нет
    /// - What: Одно нажатие клавиши (каст: спецклавиши и Enter).
    /// - Dependencies: нет
    package func pressKey(_ key: String) async throws {
        _ = try await post("/act/key", ["key": key])
    }

    /// - Input: текст, селектор поля, флаг человеко-подобного ввода и флаг Enter.
    /// - Output: нет; бросает ошибку 14, если текст не дошёл до поля за три попытки.
    /// - What: кликает в центр поля, печатает и сверяет текст, при нужде жмёт Enter.
    /// - Dependencies: `rect(of:)`, `post`, `verifyText`.
    package func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {
        let point = try await rect(of: selector)
        _ = try await post("/act/click", ["x": point.x, "y": point.y])
        try await Task.sleep(nanoseconds: 200_000_000)

        var succeeded = false
        for attempt in 0..<3 {
            _ = try await post("/act/type", ["text": text])
            if (try? await verifyText(text, in: selector)) == true {
                succeeded = true
                break
            }
            if attempt < 2 {
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        guard succeeded else {
            throw error(14, "Текст не дошёл до поля \(selector)")
        }

        if pressEnter {
            _ = try await post("/act/key", ["key": "Enter"])
        }
    }

    /// - Input: ожидаемый текст и селектор поля.
    /// - Output: true, если значение поля содержит текст.
    /// - What: читает `value` у textarea и `innerText` у остальных элементов.
    /// - Dependencies: `evaluate`, `WebJSString`.
    private func verifyText(_ text: String, in selector: String) async throws -> Bool {
        let script = """
        (() => {
          const el = document.querySelector(\(WebJSString.encode(selector)));
          if (!el) return false;
          const value = el.tagName === 'TEXTAREA' ? el.value : el.innerText;
          return (value || '').includes(\(WebJSString.encode(text)));
        })()
        """
        return (try await evaluate(script) as? Bool) ?? false
    }

    /// - Input: CSS-селектор.
    /// - Output: нет; бросает ошибку 12 для отсутствующего и 16 для отключённого элемента.
    /// - What: клик в центр видимого элемента через `/act/click`.
    /// - Dependencies: `evaluate`, `post`.
    package func click(selector: String) async throws {
        let script = """
        (() => {
          const el = document.querySelector(\(WebJSString.encode(selector)));
          if (!el) return {kind: 'missing'};
          const r = el.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return {kind: 'missing'};
          const disabled = el.disabled || el.getAttribute('aria-disabled') === 'true';
          if (disabled) return {kind: 'disabled'};
          return {kind: 'ok', x: r.left + r.width / 2, y: r.top + r.height / 2};
        })()
        """
        guard let value = try await evaluate(script) as? [String: Any] else {
            throw error(12, "Элемент не найден: \(selector)")
        }
        switch value["kind"] as? String {
        case "ok":
            guard let x = value["x"] as? Double, let y = value["y"] as? Double else {
                throw error(12, "Элемент не найден: \(selector)")
            }
            _ = try await post("/act/click", ["x": x, "y": y])
        case "disabled":
            throw error(16, "Кнопка присутствует, но отключена: \(selector)")
        default:
            throw error(12, "Элемент не найден: \(selector)")
        }
    }

    /// - Input: селектор и текст.
    /// - Output: true, если элемент нашёлся и клик отправлен.
    /// - What: ищет точное совпадение текста, затем вхождение, и кликает в центр.
    /// - Dependencies: `evaluate`, `post`.
    @discardableResult
    package func clickByText(selector: String, text: String) async throws -> Bool {
        let script = """
        (() => {
          const els = [...document.querySelectorAll(\(WebJSString.encode(selector)))];
          const target = els.find(e => (e.innerText || '').trim() === \(WebJSString.encode(text)))
                       || els.find(e => (e.innerText || '').includes(\(WebJSString.encode(text))));
          if (!target) return null;
          const r = target.getBoundingClientRect();
          return {x: r.left + r.width / 2, y: r.top + r.height / 2};
        })()
        """
        guard let value = try await evaluate(script) as? [String: Any],
              let x = value["x"] as? Double,
              let y = value["y"] as? Double else {
            return false
        }
        _ = try await post("/act/click", ["x": x, "y": y])
        return true
    }

    /// - Input: селектор и текст.
    /// - Output: true, если элемент нашёлся и клик отправлен.
    /// - What: среди видимых элементов берёт точное совпадение текста или самый короткий
    ///   текст с этим началом; пробелы нормализуются.
    /// - Dependencies: `evaluate`, `post`.
    @discardableResult
    package func clickVisibleTextExact(selector: String, text: String) async throws -> Bool {
        let script = """
        (() => {
          const norm = s => (s || '').replace(/\\s+/g, ' ').trim();
          const want = norm(\(WebJSString.encode(text)));
          if (!want) return null;
          const els = [...document.querySelectorAll(\(WebJSString.encode(selector)))]
            .filter(e => e.getClientRects().length > 0);
          let best = null, bestLen = Infinity;
          for (const e of els) {
            const t = norm(e.innerText);
            if (!t) continue;
            if (t === want) { best = e; break; }
            if (t.startsWith(want) && t.length < bestLen) { best = e; bestLen = t.length; }
          }
          if (!best) return null;
          const r = best.getBoundingClientRect();
          return {x: r.left + r.width / 2, y: r.top + r.height / 2};
        })()
        """
        guard let value = try await evaluate(script) as? [String: Any],
              let x = value["x"] as? Double,
              let y = value["y"] as? Double else {
            return false
        }
        _ = try await post("/act/click", ["x": x, "y": y])
        return true
    }
}

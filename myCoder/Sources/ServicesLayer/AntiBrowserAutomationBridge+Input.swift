import CoreFoundation
import Foundation
import MyCoderCore
import MyCoderServicesExecution

/// Unchanging loopback destination and authorization for one input sequence.
struct BrowserInputConnection: Equatable {
    let baseURL: String
    let token: String
    let epoch: UUID
}

/// Only fixed selector operations and active input, not the recovery REST path.
struct BrowserInputTransaction {
    let dispatch: (String, [String: Any], () throws -> Void) async throws -> Void
    let evaluate: (String) async throws -> Any?

    /// - Input: operation, payload and optional synchronous validity check.
    /// - Output: an explicit input acknowledgement or error.
    /// - What: validates wheel state immediately before an active input dispatch.
    /// - Dependencies: dispatch.
    func send(_ path: String, _ body: [String: Any], validate: @escaping () throws -> Void = {}) async throws {
        try await dispatch(path, body, validate)
    }
}

// MainActor is reentrant across network awaits. One explicit permit spans
// validation and input across all bridges in this app, not external clients.
private let browserRequestPermit = AsyncSemaphore(limit: 1)

/// - Input: one request or input sequence.
/// - Output: its value or error.
/// - What: serializes requests from this app.
/// - Dependencies: AsyncSemaphore, Task.
func withBrowserRequestPermit<T>(_ operation: () async throws -> T) async throws -> T {
    try Task.checkCancellation()
    await browserRequestPermit.acquire()
    do {
        try Task.checkCancellation()
        let value = try await operation()
        await browserRequestPermit.release()
        return value
    } catch {
        await browserRequestPermit.release()
        throw error
    }
}

private final class BrowserInputNoRedirect: NSObject, URLSessionTaskDelegate {
    /// - Input: redirect response, proposed request and completion handler.
    /// - Output: nil redirect destination.
    /// - What: keeps browser input on its captured local endpoint.
    /// - Dependencies: URLSessionTaskDelegate.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Fixed direct REST transport for physical input and captured local tool calls.
/// No redirect, cache, cookie or credential storage can retarget a request.
let browserRESTNoRedirectSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    return URLSession(configuration: config, delegate: BrowserInputNoRedirect(), delegateQueue: nil)
}()

extension AntiBrowserAutomationBridge {
    /// - Input: active input endpoint and its documented payload.
    /// - Output: acknowledged input or error.
    /// - What: obtains an active target witness on the same configured endpoint.
    /// - Dependencies: withBrowserInput.
    func activeInput(_ path: String, _ body: [String: Any],
                     connection: BrowserInputConnection? = nil) async throws {
        try await withBrowserInput(connection: connection) { try await $0.send(path, body) }
    }

    /// - Input: existing-tab operations for one user input sequence.
    /// - Output: operation result or error, never a fallback to another tab.
    /// - What: holds the app-local permit without creating or activating tabs.
    /// - Dependencies: BrowserInputTransaction, request.
    func withBrowserInput<T>(connection: BrowserInputConnection? = nil,
                             _ operation: (BrowserInputTransaction) async throws -> T) async throws -> T {
        let endpoint = connection ?? browserConnection
        return try await withBrowserRequestPermit {
            try checkBrowserInputConnection(endpoint)
            try await requireConfiguredBrowserEndpoint()
            try checkBrowserInputConnection(endpoint)
            let transaction = BrowserInputTransaction(
                dispatch: { path, body, validate in
                    try await self.sendBrowserInput(path, body, endpoint: endpoint, validate: validate)
                },
                evaluate: { script in try await self.evaluateBrowserInput(script, endpoint: endpoint) }
            )
            return try await operation(transaction)
        }
    }

    /// - Input: an action, payload and immutable connection.
    /// - Output: confirmed success only when the server acknowledges it.
    /// - What: checks the exact active key before each physical input, without retry.
    /// - Dependencies: request, browserRESTNoRedirectSession.
    private func sendBrowserInput(_ path: String, _ body: [String: Any],
                                  endpoint: BrowserInputConnection,
                                  validate: () throws -> Void) async throws {
        guard ["/act/click", "/act/type", "/act/key", "/act/scroll"].contains(path) else {
            throw error(22, "Unsupported browser input operation")
        }
        let response = try await requestBrowserInput("/tabs", body: nil, method: "GET", endpoint: endpoint)
        guard hasExactActiveTab(response) else {
            throw error(21, "Select the matching myCoder browser tab before sending input.")
        }
        // The API only accepts active-tab actions. Another process or the
        // browser UI can still switch tabs after this last observation.
        try validate()
        let result = try await requestBrowserInput(path, body: body, endpoint: endpoint)
        guard Self.inputBool(result["ok"]) == true else {
            throw error(22, "The browser did not acknowledge input.")
        }
    }

    /// - Input: a fixed selector script and immutable connection.
    /// - Output: the result, without trying to recover a missing tab.
    /// - What: computes or verifies input against the exact existing keyed tab.
    /// - Dependencies: request, browserRESTNoRedirectSession.
    private func evaluateBrowserInput(_ script: String, endpoint: BrowserInputConnection) async throws -> Any? {
        let result = try await requestBrowserInput("/page/evaluate", body: ["tab_key": tabKey, "script": script],
                                                   endpoint: endpoint)
        if let errorValue = result["error"] {
            let text = (errorValue as? [String: Any])?["message"] as? String ?? "исключение"
            throw error(5, "JS: \(text)")
        }
        return result["result"]
    }

    /// - Input: one fixed-route browser request on a captured connection.
    /// - Output: a current response, or the first failure; never replayed.
    /// - What: invalidates queued input on authorization failure without refreshing credentials.
    /// - Dependencies: request, invalidateBrowserInputConnection.
    private func requestBrowserInput(_ path: String, body: [String: Any]?, method: String = "POST",
                                     endpoint: BrowserInputConnection) async throws -> [String: Any] {
        try checkBrowserInputConnection(endpoint)
        do {
            let result = try await request(path, body: body, method: method,
                                           connection: endpoint, session: browserRESTNoRedirectSession)
            try checkBrowserInputConnection(endpoint)
            return result
        } catch {
            if Self.apiFailure(of: error)?.isUnauthorized == true {
                invalidateBrowserInputConnection(endpoint)
            }
            throw error
        }
    }

    /// - Input: the listing returned by the existing engine.
    /// - Output: whether its sole active row is the unique exact key.
    /// - What: refuses malformed, duplicate or foreign rows as input targets.
    /// - Dependencies: inputBool.
    private func hasExactActiveTab(_ response: [String: Any]) -> Bool {
        guard let tabs = response["tabs"] as? [[String: Any]] else { return false }
        var exactCount = 0
        var activeCount = 0
        var exactIsActive = false
        for row in tabs {
            guard let key = row["key"] as? String, !key.isEmpty,
                  let active = Self.inputBool(row["active"]) else { return false }
            let exact = key.utf8.elementsEqual(tabKey.utf8)
            if exact {
                exactCount += 1
                exactIsActive = active
            }
            if active { activeCount += 1 }
        }
        return exactCount == 1 && activeCount == 1 && exactIsActive
    }

    /// - Input: a JSON scalar.
    /// - Output: a real JSON Boolean, not Foundation's numeric coercion.
    /// - What: rejects malformed tab and action status values.
    /// - Dependencies: CoreFoundation.
    private static func inputBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// - Input: the connection captured before the first request.
    /// - Output: cancellation on retirement, task cancellation or reconfiguration.
    /// - What: stops stale sequences from using a different endpoint or token.
    /// - Dependencies: checkBrowserInputLifetime, browserConnection.
    private func checkBrowserInputConnection(_ endpoint: BrowserInputConnection) throws {
        try checkBrowserInputLifetime()
        guard browserConnection == endpoint else { throw CancellationError() }
    }

    /// Центр видимого элемента по селектору (viewport-координаты).
    /// - Input: `selector` — String
    /// - Output: (x: Double, y: Double)
    /// - What: Центр видимого элемента по селектору (viewport-координаты).
    /// - Dependencies: `WebJSString.encode`
    private func rect(of selector: String, in input: BrowserInputTransaction) async throws -> (x: Double, y: Double) {
        let script = """
        (() => {
          const el = document.querySelector(\(WebJSString.encode(selector)));
          if (!el) return null;
          const r = el.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return null;
          return {x: r.left + r.width / 2, y: r.top + r.height / 2};
        })()
        """
        guard let value = try await input.evaluate(script) as? [String: Any],
              let x = value["x"] as? Double,
              let y = value["y"] as? Double else {
            throw error(12, "Элемент не найден: \(selector)")
        }
        return (x, y)
    }

    /// Ввод текста в СФОКУСИРОВАННЫЙ элемент страницы (каст: клавиатура).
    /// - Input: `text` — String
    /// - Output: нет
    /// - What: Ввод текста в СФОКУСИРОВАННЫЙ элемент страницы (каст: клавиатура).
    /// - Dependencies: нет
    package func typeTextGlobal(_ text: String) async throws {
        try await activeInput("/act/type", ["text": text])
    }

    /// Одно нажатие клавиши (каст: спецклавиши и Enter).
    /// - Input: `key` — String
    /// - Output: нет
    /// - What: Одно нажатие клавиши (каст: спецклавиши и Enter).
    /// - Dependencies: нет
    package func pressKey(_ key: String) async throws {
        try await activeInput("/act/key", ["key": key])
    }

    /// - Input: текст, селектор поля, флаг человеко-подобного ввода и флаг Enter.
    /// - Output: нет; бросает ошибку 14, если текст не дошёл до поля за три попытки.
    /// - What: кликает в центр поля, печатает и сверяет текст, при нужде жмёт Enter.
    /// - Dependencies: `rect(of:)`, `post`, `verifyText`.
    package func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {
        try await withBrowserInput { input in
            let point = try await rect(of: selector, in: input)
            try await input.send("/act/click", ["x": point.x, "y": point.y])
            try await Task.sleep(nanoseconds: 200_000_000)

            var succeeded = false
            for attempt in 0..<3 {
                try await input.send("/act/type", ["text": text])
                if try await verifyText(text, in: selector, input: input) {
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
                try await input.send("/act/key", ["key": "Enter"])
            }
        }
    }

    /// - Input: ожидаемый текст и селектор поля.
    /// - Output: true, если значение поля содержит текст.
    /// - What: читает `value` у textarea и `innerText` у остальных элементов.
    /// - Dependencies: `evaluate`, `WebJSString`.
    private func verifyText(_ text: String, in selector: String, input: BrowserInputTransaction) async throws -> Bool {
        let script = """
        (() => {
          const el = document.querySelector(\(WebJSString.encode(selector)));
          if (!el) return false;
          const value = el.tagName === 'TEXTAREA' ? el.value : el.innerText;
          return (value || '').includes(\(WebJSString.encode(text)));
        })()
        """
        return (try await input.evaluate(script) as? Bool) ?? false
    }

    /// - Input: CSS-селектор.
    /// - Output: нет; бросает ошибку 12 для отсутствующего и 16 для отключённого элемента.
    /// - What: клик в центр видимого элемента через `/act/click`.
    /// - Dependencies: `evaluate`, `post`.
    package func click(selector: String) async throws {
        try await withBrowserInput { input in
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
            guard let value = try await input.evaluate(script) as? [String: Any] else {
                throw error(12, "Элемент не найден: \(selector)")
            }
            switch value["kind"] as? String {
            case "ok":
                guard let x = value["x"] as? Double, let y = value["y"] as? Double else {
                    throw error(12, "Элемент не найден: \(selector)")
                }
                try await input.send("/act/click", ["x": x, "y": y])
            case "disabled":
                throw error(16, "Кнопка присутствует, но отключена: \(selector)")
            default:
                throw error(12, "Элемент не найден: \(selector)")
            }
        }
    }

    /// - Input: селектор и текст.
    /// - Output: true, если элемент нашёлся и клик отправлен.
    /// - What: ищет точное совпадение текста, затем вхождение, и кликает в центр.
    /// - Dependencies: `evaluate`, `post`.
    @discardableResult
    package func clickByText(selector: String, text: String) async throws -> Bool {
        try await withBrowserInput { input in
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
            guard let value = try await input.evaluate(script) as? [String: Any],
                  let x = value["x"] as? Double,
                  let y = value["y"] as? Double else {
                return false
            }
            try await input.send("/act/click", ["x": x, "y": y])
            return true
        }
    }

    /// - Input: селектор и текст.
    /// - Output: true, если элемент нашёлся и клик отправлен.
    /// - What: среди видимых элементов берёт точное совпадение текста или самый короткий
    ///   текст с этим началом; пробелы нормализуются.
    /// - Dependencies: `evaluate`, `post`.
    @discardableResult
    package func clickVisibleTextExact(selector: String, text: String) async throws -> Bool {
        try await withBrowserInput { input in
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
            guard let value = try await input.evaluate(script) as? [String: Any],
                  let x = value["x"] as? Double,
                  let y = value["y"] as? Double else {
                return false
            }
            try await input.send("/act/click", ["x": x, "y": y])
            return true
        }
    }
}

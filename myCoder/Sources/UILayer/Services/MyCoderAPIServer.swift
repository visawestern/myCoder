import Foundation
import Network
import os.log

private let apiLog = OSLog(subsystem: "com.mycoder.app", category: "api")

/// Local HTTP API server for myCoder testing and integration.
/// Provides endpoints to list providers/models/chats and send messages.
package final class MyCoderAPIServer {
    package static let shared = MyCoderAPIServer()
    package static let fixedPort: UInt16 = 8766
    /// Deadline for `POST /api/context-preview`. The preview runs the real
    /// pipeline: planner + impact + board build on a 1000-file project. The
    /// collection itself is capped by the shared five-minute budget
    /// (`ContextCollectionBudget.total`); this HTTP deadline only adds the
    /// room to hand the answer back, so the endpoint never becomes a second,
    /// larger ceiling for the collection itself (user directive 2026-11-08).
    ///
    /// The point planner itself carries NO timeout (user directive
    /// 2026-12-03) — it waits for the model's answer or a connection error —
    /// so this deadline is not a proxy for a planner budget.
    package static let contextPreviewDeadline: TimeInterval = ContextCollectionBudget.total + 60
    private var listener: NWListener?
    /// Отдельный HTTPS-листнер для защищённого соединения myCoder↔myCoder.
    package var remoteListener: NWListener?
    /// Сессионные AES-128 ключи, полученные по HTTPS-handshake.
    package var remoteSessionKeys: [String: Data] = [:]
    /// DI-шов: тесты подменяют UserDefaults изолированным хранилищем.
    package var remoteTokenStore: RemoteTokenStoring = UserDefaultsRemoteTokenStore()
    package let queue = DispatchQueue(label: "mycoder.api.server")
    /// Priority for lightweight GET routes. Production keeps `.utility` so
    /// background UI work is never starved; tests raise it to `.userInitiated`
    /// because a fully loaded SwiftPM run can otherwise delay a response past
    /// the HTTP client's timeout (observed 2026-11-23).
    package var lightRoutePriority: TaskPriority = .utility
    /// Готовность движка для `engineBridge`: прод читает реальный
    /// `EngineStatusCenter`, тесты инъецируют фиксированное значение — иначе
    /// процессный синглтон переводят в .ready параллельные suite'ы.
    package var isEngineReadyForBridge: (() -> Bool)? = nil
    /// DI-шов токена API (аудит C4). Задан — используется как есть (тесты);
    /// nil — при `start()` токен берётся из `apiTokenProvider`
    /// (`MYCODER_API_TOKEN` или `~/.mycoder/api-token`).
    package var apiToken: String?
    /// Источник `AppState` для хендлеров. nil — process-wide глобал
    /// `__myCoderAppState` (прод). Тесты подменяют замыканием: чужой suite не
    /// должен видеть и мутировать состояние этого сервера (DI-шов в стиле
    /// `apiTokenProvider`).
    package var appStateProvider: (@MainActor () -> AppState?)?
    /// Состояние приложения, с которым работает этот сервер.
    @MainActor
    /// - Input: нет
    /// - Output: AppState?
    /// - What: Состояние приложения, с которым работает этот сервер.
    /// - Dependencies: `AppState`
    package func currentAppState() -> AppState? {
        if let appStateProvider { return appStateProvider() }
        return __myCoderAppState
    }
    /// Источник токена для прода. nil из провайдера → все запросы 401.
    package var apiTokenProvider: () -> String? = {
        do {
            return try MyCoderAPIToken.loadOrCreate()
        } catch {
            MyCoderAPIServer.appendLog("API token unavailable: \(error) — all requests will be rejected")
            return nil
        }
    }
    /// Наблюдатель для тестов: вызывается прямо перед `routeRequest` из
    /// HTTP-пути. Позволяет доказать, что отклонённый запрос не исполнялся.
    package var routeObserver: ((_ method: String, _ path: String) -> Void)?
    private(set) var port: Int = 0
    
    /// Дописывает строку с меткой времени в лог `api-server.log`.
    ///
    /// - Input: текст сообщения.
    /// - Output: нет (побочный эффект — запись в файл).
    /// - What: формирует строку `[HH:mm:ss.SSS] message`, создаёт каталог логов; если файл открывается — дописывает в конец, иначе создаёт файл заново. Ошибки ввода-вывода молча игнорируются.
    /// - Dependencies: `MyCoderPaths.logFile`, `FileManager`, `FileHandle`.
    package static func appendLog(_ message: String) {
        AppLog.append(message)
    }


    /// Выполняет чтение на главном акторе и возвращает значение.
    ///
    /// Явная обёртка вместо `MainActor.run`: в Swift 6.3 его вывод типа
    /// требует `resultType:` при замыкании из одного выражения, а нам нужен
    /// простой читаемый вызов. Всё, что трогает `AppState`, обязано идти
    /// через этот помощник.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Выполняет чтение на главном акторе и возвращает значение.
    /// - Dependencies: нет
    package static func mainRead<T>(_ body: @MainActor () -> T) -> T {
        body()
    }
    
    /// Останавливает listener. Вызывается при выходе из приложения, чтобы
    /// последний запрос не ушёл в мост, который сейчас умрёт (живой прогон
    /// 2026-11-04). Повторный вызов — no-op.
    /// - Input: нет
    /// - Output: нет
    /// - What: Отменяет REST- и удалённый listener, забывает сессионные ключи и сбрасывает фактический порт: после остановки `boundPort()` снова nil, а не номер, который ОС уже может выдать другому процессу (книга, п. 6.6). Порт сбрасывается на `queue` — там же его пишет обработчик `.ready`; уже стоящий в очереди `.ready` исполняется раньше сброса. Нельзя вызывать с самой `queue` (deadlock).
    /// - Dependencies: `NWListener.cancel`, `queue`, `MyCoderAPIServer.appendLog`.
    package func stop() {
        listener?.cancel()
        listener = nil
        remoteListener?.cancel()
        remoteListener = nil
        remoteSessionKeys.removeAll()
        queue.sync { port = 0 }
        Self.appendLog("MyCoderAPIServer.stop() called")
    }

    /// Фактический порт слушателя REST API.
    ///
    /// - Input: нет.
    /// - Output: порт после `.ready` (при `start(port: 0)` — выданный ОС); nil, пока слушатель не поднят и после `stop()`.
    /// - What: читает `port` на `queue` — там же его пишет обработчик `.ready`, поэтому без гонки. Нельзя вызывать с самой `queue` (deadlock).
    /// - Dependencies: `queue`.
    package func boundPort() -> UInt16? {
        queue.sync { port > 0 ? UInt16(port) : nil }
    }

    /// Порт, на котором REST API будет слушать.
    ///
    /// - Input: `requested` — порт вызывающего (по умолчанию `fixedPort` = 8766); `environment` — переменные окружения процесса.
    /// - Output: для штатного `fixedPort` — `MYCODER_API_PORT`, если это целое число 1…65535; во всех остальных случаях — `requested`.
    /// - What: одна точка выбора порта для `start(port:)` и для ручных тестов, которые ходят в живое приложение: клиент берёт тот же номер, что и сервер, а не повторяет литерал (книга, п. 6.6). Переменная заменяет только штатный порт: явный порт вызывающего, в том числе 0 у тестов (порт выдаёт ОС), она не перебивает — иначе экспортированная переменная снова свела бы параллельные тесты на один номер. Нечисловое, нулевое или слишком большое значение игнорируется.
    /// - Dependencies: нет.
    package static func configuredPort(
        requested: UInt16 = MyCoderAPIServer.fixedPort,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UInt16 {
        // Второй экземпляр приложения поднимает REST на другом порту, чтобы
        // проверять удалённое соединение двумя живыми окнами myCoder.
        guard requested == fixedPort,
              let raw = environment["MYCODER_API_PORT"],
              let envPort = UInt16(raw), envPort > 0 else { return requested }
        return envPort
    }

    /// Запускает локальный HTTP-листнер REST API на 127.0.0.1.
    ///
    /// - Input: `endpointPort` — порт по умолчанию (`fixedPort` = 8766); его переопределяет env `MYCODER_API_PORT` (см. `configuredPort`).
    /// - Output: нет (запускает `NWListener`, пишет статус в лог).
    /// - What: повторный вызов при живом listener — no-op. Если `apiToken` не задан, грузит его из `apiTokenProvider` (env `MYCODER_API_TOKEN` или `~/.mycoder/api-token`, 0600); nil-токен означает 401 на все запросы. Привязка только к loopback IPv4, чтобы API не был доступен из LAN. Новые соединения передаёт в `handleConnection`.
    /// - Dependencies: `NWListener`/`NWParameters`, `MyCoderAPIToken`, `configuredPort`, очередь `queue`, `MyCoderAPIServer.appendLog`.
    package func start(port endpointPort: UInt16 = MyCoderAPIServer.fixedPort) {
        Self.appendLog("MyCoderAPIServer.start() called")
        guard listener == nil else { return }
        // Аудит C4: токен грузится до первого запроса. nil → все запросы 401.
        if apiToken == nil {
            apiToken = apiTokenProvider()
            Self.appendLog("API token file: \(MyCoderAPIToken.fileURL(homeDirectory: FileManager.default.homeDirectoryForCurrentUser).path)")
        }
        let listenPort = Self.configuredPort(requested: endpointPort)
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let port = NWEndpoint.Port(rawValue: listenPort)!
            // This API can mutate app state, so never expose it on the LAN.
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            listener = try NWListener(using: params)
            listener?.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    // Фактический порт: при `start(port: 0)` ОС выдаёт свой —
                    // его берём у листнера, иначе сообщаем запрошенный.
                    let bound = self?.listener?.port?.rawValue ?? listenPort
                    self?.port = Int(bound)
                    let msg = "myCoder API server ready on http://127.0.0.1:\(bound)"
                    os_log("%{public}@", log: apiLog, type: .info, msg)
                    Self.appendLog(msg)
                case .failed(let error):
                    Self.appendLog("API server failed: \(error)")
                default:
                    break
                }
            }
            listener?.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener?.start(queue: queue)
        } catch {
           AppLog.append("Failed to start API server: \(error)")
        }
    }
    
    /// Принимает новое TCP-соединение и начинает чтение HTTP-запроса.
    ///
    /// - Input: `connection` — входящее соединение `NWConnection`.
    /// - Output: нет.
    /// - What: запускает соединение на очереди сервера и передаёт его в `receiveHTTPRequest`.
    /// - Dependencies: `queue`, `receiveHTTPRequest`.
    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(connection)
    }
    
    /// Накапливает байты запроса, проверяет токен и отдаёт запрос в маршрутизатор.
    ///
    /// - Input: `connection` — соединение; `accumulated` — уже полученные байты (рекурсивный дочитывающий вызов).
    /// - Output: нет (отправляет HTTP-ответ и закрывает соединение).
    /// - What: читает до 64 КБ за раз; буфер больше 4 МБ даёт 413. Ждёт конец заголовков `\r\n\r\n`, затем проверяет адресата (`checkRequestOrigin`: loopback-`Host` с портом сервера, без чужого `Origin`; иначе 400/403 — защита от DNS-rebinding), затем токен по заголовкам до чтения тела (иначе 401), валидирует `Content-Length` (отрицательный — 400), дочитывает тело, разбирает метод/путь/query и выполняет `routeRequest` в отдельной `Task` с приоритетом по `isHeavyRoute`. Обрыв соединения без данных — `cancel()`.
    /// - Dependencies: `checkRequestOrigin`, `originRejectedResponse`, `port`, `isAuthorized`, `apiToken`, `contentLength(in:)`, `isHeavyRoute`, `routeRequest`, `routeObserver`, `lightRoutePriority`, `sendResponse`.
    private func receiveHTTPRequest(_ connection: NWConnection, accumulated: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = accumulated
            if let data, !data.isEmpty {
                buffer.append(data)
            }
            guard !buffer.isEmpty else {
                connection.cancel()
                return
            }
            guard buffer.count <= 4 * 1024 * 1024 else {
                self.sendResponse(self.payloadTooLarge(), on: connection)
                return
            }

            let separator = Data("\r\n\r\n".utf8)
            guard let headerRange = buffer.range(of: separator) else {
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveHTTPRequest(connection, accumulated: buffer)
                }
                return
            }

            let header = String(decoding: buffer.prefix(upTo: headerRange.lowerBound), as: UTF8.self)
            // Аудит 8.3 (DNS-rebinding): чужой Host или Origin браузера
            // отклоняются до токена и до роутера. `port` пишется и читается
            // на `queue` — гонки нет; до `.ready` порт берётся у листнера.
            let serverPort = self.port > 0 ? self.port : Int(self.listener?.port?.rawValue ?? 0)
            let originCheck = Self.checkRequestOrigin(header: header, serverPort: serverPort)
            guard originCheck == .allowed else {
                self.sendResponse(self.originRejectedResponse(originCheck), on: connection)
                return
            }
            // Аудит C4: токен проверяется по заголовкам, до чтения тела —
            // неавторизованный запрос не исполняется и не буферизуется.
            guard Self.isAuthorized(header: header, expected: self.apiToken) else {
                self.sendResponse(self.unauthorizedResponse(), on: connection)
                return
            }
            let contentLength = Self.contentLength(in: header)
            // Аудит C1: отрицательная длина раньше роняла процесс на диапазоне.
            guard contentLength >= 0 else {
                self.sendResponse(self.badContentLengthResponse(), on: connection)
                return
            }
            let bodyStart = headerRange.upperBound
            let available = buffer.count - bodyStart
            guard available >= contentLength else {
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveHTTPRequest(connection, accumulated: buffer)
                }
                return
            }

            let body = String(decoding: buffer[bodyStart..<(bodyStart + contentLength)], as: UTF8.self)
            let lines = header.components(separatedBy: "\r\n")
            let requestLine = lines.first ?? ""
            let parts = requestLine.components(separatedBy: " ")
            let method = parts.count > 0 ? parts[0] : "GET"
            let rawPath = parts.count > 1 ? parts[1] : "/"
            var path = rawPath
            var query: String = ""
            if let queryStart = rawPath.firstIndex(of: "?") {
                path = String(rawPath[..<queryStart])
                query = String(rawPath[rawPath.index(after: queryStart)...])
            }
            // Аудит B1: каждый запрос обслуживается собственной задачей.
            // Долгий POST больше не держит очередь слушателя, а два чата
            // могут идти одновременно: у каждого свой `Task` и свой
            // `NWConnection`, общего семафора между ними нет.
            let priority: TaskPriority = Self.isHeavyRoute(method: method, path: path)
                ? .userInitiated
                : lightRoutePriority
            Task(priority: priority) { [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                self.routeObserver?(method, path)
                let response = await self.routeRequest(
                    method: method,
                    path: path,
                    body: body,
                    query: query
                )
                self.sendResponse(response, on: connection)
            }
        }
    }

    /// Классифицирует запрос: тяжёлые (долгие/мутирующие) получают более
    /// высокий приоритет задачи, чтобы долгий POST не ждал за быстрыми
    /// чтениями. Само выполнение всегда идёт в отдельной задаче.
    ///
    /// Вход: HTTP-метод и путь. Выход: true для POST и долгих GET
    /// (inspect/scroll/screenshot). Зависимости: нет.
    package static func isHeavyRoute(method: String, path: String) -> Bool {
        if method == "POST" { return true }
        let heavyReads = ["/api/inspect", "/api/scroll", "/api/screenshot"]
        return heavyReads.contains(path)
    }

    /// Извлекает значение заголовка `Content-Length`.
    ///
    /// - Input: `header` — текст HTTP-заголовков.
    /// - Output: длина тела; 0 при отсутствии или нечисловом значении, -1 при отрицательном.
    /// - What: ищет строку `content-length` без учёта регистра и разбирает число; -1 заставляет приём ответить 400 вместо построения невалидного диапазона.
    /// - Dependencies: нет.
    package static func contentLength(in header: String) -> Int {
        for line in header.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" else {
                continue
            }
            // Нечисловое значение → 0 (как раньше); отрицательное → -1, и
            // приём отвечает 400 вместо построения невалидного диапазона.
            guard let value = Int(parts[1].trimmingCharacters(in: .whitespaces)) else { return 0 }
            return value < 0 ? -1 : value
        }
        return 0
    }

    /// Отправляет готовый HTTP-ответ и закрывает соединение.
    ///
    /// - Input: `response` — полный текст ответа; `connection` — соединение клиента.
    /// - Output: нет.
    /// - What: пишет UTF-8 байты ответа и после `contentProcessed` вызывает `cancel()`.
    /// - Dependencies: `NWConnection`.
    private func sendResponse(_ response: String, on connection: NWConnection) {
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Формирует ответ 413 для слишком большого тела.
    ///
    /// - Input: нет.
    /// - Output: строка HTTP-ответа `413 Payload Too Large` с JSON-ошибкой.
    /// - What: статический текст про лимит 4 МБ.
    /// - Dependencies: нет.
    private func payloadTooLarge() -> String {
        return "HTTP/1.1 413 Payload Too Large\r\nContent-Type: application/json\r\n\r\n{\"error\":\"request body exceeds 4 MB\"}"
    }

    /// Диспетчеризует запрос по паре (метод, путь) на обработчики REST API.
    ///
    /// - Input: `method` — HTTP-метод; `path` — путь без query; `body` — тело запроса; `query` — строка запроса.
    /// - Output: полный текст HTTP-ответа (статус, заголовки, JSON).
    /// - What: `switch` по (method, path) вызывает соответствующий обработчик (`/api/actions`, `/api/action`, `/api/state`, `/api/providers`, `/api/chats` и др.); неизвестная пара (метод, путь) → `notFound()` (404). Токен проверяется раньше, в `receive`.
    /// - Dependencies: обработчики `handle*`, `jsonResponse`, `providersInfo`, состояние приложения через `mainRead`.
    package func routeRequest(method: String, path: String, body: String, query: String = "") async -> String {
        switch (method, path) {
        case ("GET", "/api/actions"):
            return await handleActions()
        case ("POST", "/api/action"):
            return await handleAction(body: body)
        case ("GET", "/api/state"):
            return await handleState()
        case ("GET", "/api/providers"):
            return await jsonResponse(providersInfo())
        case ("GET", "/api/chats"):
            return await jsonResponse(chatsInfo())
        case ("GET", "/api/messages"):
            return await jsonResponse(messagesInfo())
        case ("POST", "/api/send"):
            return await handleSend(body: body)
        case ("POST", "/api/select"):
            return await handleSelect(body: body)
        case ("POST", "/api/refresh-models"):
            return await handleRefreshModels(body: body)
        case ("POST", "/api/evaluate"):
            return await handleEvaluate(body: body)
        case ("GET", "/api/webviews"):
            return await handleWebviews()
        case ("POST", "/api/save-session"):
            return await handleSaveSession(body: body)
        case ("GET", "/api/inspect"):
            return await handleInspect(body: body)
        case ("POST", "/api/inspect"):
            return await handleInspect(body: body)
        case ("GET", "/api/debug/cursor"):
            return await handleCursorDebug()
        case ("POST", "/api/discover-models"):
            return await handleDiscoverModels()
        case ("POST", "/api/add-account"):
            return await handleAddAccount(body: body)
        case ("POST", "/api/add-vendor"):
            return await handleAddVendor(body: body)
        case ("POST", "/api/web-login-check"):
            return await handleWebLoginCheck(body: body)
        case ("GET", "/api/web-login-status"):
            return await handleWebLoginStatus()
        case ("POST", "/api/open-login"):
            return await handleOpenLogin(body: body)
        case ("POST", "/api/send-and-wait"):
            return await handleSendAndWait(body: body)
        case ("POST", "/api/update-provider-url"):
            return await handleUpdateProviderURL(body: body)
        case ("POST", "/api/set-web-model"):
            return await handleSetWebModel(body: body)
        case ("GET", "/api/scroll"):
            return await handleScroll(query: query)
        case ("POST", "/api/scroll"):
            return await handleScroll(body: body, query: query)
        case ("GET", "/api/screenshot"):
            return await handleScreenshot(query: query)
        case ("GET", "/api/markdown-perf"):
            return jsonResponse(MarkdownAttributedStringBuilder.statsSnapshot().dictionary)
        case ("POST", "/api/markdown-perf/reset"):
            MarkdownAttributedStringBuilder.resetStats()
            return jsonResponse(["ok": true])
        case ("GET", "/api/prompt-archive"):
            return await handlePromptArchive(query: query)
        case ("GET", "/api/events"):
            return await handleEvents(query: query)
        case ("POST", "/api/context-preview"):
            return await handleContextPreview(body: body)
        default:
            return notFound()
        }
    }
    




}

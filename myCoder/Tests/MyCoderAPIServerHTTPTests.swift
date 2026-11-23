import Foundation
import Network
import Testing
@testable import myCoder

/// Покрытие `MyCoderAPIServer` (роутер + HTTP-транспорт): вся таблица
/// маршрутов (`routeRequest` private, поэтому идём end-to-end через реальный
/// listener) + `isHeavyRoute` + start/stop. HTTP-часть включает:
/// полный запрос за одну запись, запрос, разбитый на части (накопление
/// буфера), неполный заголовок с закрытием (isComplete → cancel),
/// мусорная строка запроса (default → 404), переполнение 4MB (413),
/// разбор Content-Length (включая регистр имени и тело в запросе).
///
/// Безопасность: порт 8766 фиксирован. Если его занял РЕАЛЬНЫЙ myCoder —
/// HTTP-тесты отключены через `.enabled(if:)` (запросы ушли бы в живой
/// сервер!). Свой процесс не выставляет app state, поэтому POST-ы уходят
/// только на read-only маршруты (scroll/markdown-perf/inspect): с реальным
/// приложением за спиной POST /api/send ОТПРАВИЛ бы сообщение.
@Suite("MyCoderAPIServer — HTTP-роутер end-to-end", .serialized)
struct MyCoderAPIServerHTTPTests {

    /// Тестовый порт — не конфликтует с реальным приложением на 8766.
    private static let testPort: UInt16 = 18766
    /// Свой instance: другие suite'ы могут останавливать `.shared` параллельно.
    /// Статическая сильная ссылка важна: `stop()` снимает listener, но его
    /// `newConnectionHandler` держит `[weak self]` — если instance освободить
    /// между тестами, запоздалое соединение会得到 cancel без ответа.
    private static let testServer: MyCoderAPIServer = {
        let s = MyCoderAPIServer()
        s.lightRoutePriority = .userInitiated
        return s
    }()
    private var server: MyCoderAPIServer { Self.testServer }

    // MARK: - helpers

    /// Свободен ли порт API — СВЕЖИЙ probe (статик кешировался на процесс, и
    /// реальный myCoder мог занять порт mid-run — проверено 2026-11-19 в
    /// чанковом прогоне: тесты ушли в уже запущенное приложение).
    private func portFreeNow(timeout: TimeInterval = 0.5) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var free = true
        let connection = NWConnection(
            to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: MyCoderAPIServerHTTPTests.testPort)!),
            using: .tcp)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                free = false // слушатель уже кто-то держит
                connection.cancel()
                semaphore.signal()
            case .failed, .cancelled:
                free = true
                semaphore.signal()
            default:
                break
            }
        }
        connection.start(queue: DispatchQueue(label: "probe"))
        _ = semaphore.wait(timeout: .now() + timeout)
        return free
    }

    /// Статический gate для `.enabled(if:)` — оценивает порт один раз на
    /// процесс. Внутри тестов — СВЕЖИЙ probe (portFreeNow).
    private static var portLooksFree: Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var free = true
        let connection = NWConnection(
            to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: MyCoderAPIServerHTTPTests.testPort)!),
            using: .tcp)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: free = false; connection.cancel(); semaphore.signal()
            case .failed, .cancelled: free = true; semaphore.signal()
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "probe-static"))
        _ = semaphore.wait(timeout: .now() + 0.5)
        return free
    }

    /// Ждём, пока listener начнёт принимать соединения (bind — асинхронный).
    private func waitUntilReady() throws {
        for _ in 0..<40 {
            let semaphore = DispatchSemaphore(value: 0)
            var ok = false
            let connection = NWConnection(
                to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: MyCoderAPIServerHTTPTests.testPort)!),
                using: .tcp)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: ok = true; semaphore.signal()
                case .failed: semaphore.signal()
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "ready-probe"))
            if semaphore.wait(timeout: .now() + 0.25) == .success, ok {
                connection.cancel()
                return
            }
            connection.cancel()
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw CancellationError() // listener не поднялся
    }

    /// Сырой HTTP-ответ одним соединением. `chunks` разбивает запись на
    /// несколько send'ов (проверка накопления буфера). `closeWrite`
    /// полу-закрывает запись (isComplete) после отправки.
    private func httpRoundTrip(
        _ request: String,
        chunks: Int = 1,
        closeWrite: Bool = false
    ) throws -> (statusLine: String, body: String) {
        let data = Data(request.utf8)
        let connection = NWConnection(
            to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: MyCoderAPIServerHTTPTests.testPort)!),
            using: .tcp)
        let ready = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        connection.start(queue: DispatchQueue(label: "http-client"))
        guard ready.wait(timeout: .now() + 10) == .success else {
            throw CancellationError()
        }

        let piece = max(1, data.count / chunks)
        var offset = 0
        while offset < data.count {
            let end = min(offset + piece, data.count)
            let writeDone = DispatchSemaphore(value: 0)
            connection.send(content: data[offset..<end], completion: .contentProcessed { _ in writeDone.signal() })
            _ = writeDone.wait(timeout: .now() + 10)
            offset = end
        }
        if closeWrite {
            let halfClose = DispatchSemaphore(value: 0)
            connection.send(content: nil, isComplete: true,
                            completion: .contentProcessed { _ in halfClose.signal() })
            _ = halfClose.wait(timeout: .now() + 2)
        }

        var received = Data()
        let readDone = DispatchSemaphore(value: 0)
        func readMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { chunk, _, isComplete, _ in
                if let chunk, !chunk.isEmpty { received.append(chunk) }
                if isComplete { readDone.signal(); return }
                if chunk?.isEmpty ?? true {
                    readDone.signal()  // сервер закрыл (EOF без данных или после ответа)
                    return
                }
                readMore()
            }
        }
        readMore()
        // Под нагрузкой чанка сервер отвечает >5с (долгие POST/полный
        // слушатель) — окно 30с вместо 5с.
        _ = readDone.wait(timeout: .now() + 30)
        connection.cancel()
        guard !received.isEmpty else { return ("", "") }
        return parse(received)
    }

    private func parse(_ data: Data) -> (statusLine: String, body: String) {
        let text = String(decoding: data, as: UTF8.self)
        guard let separator = text.range(of: "\r\n\r\n") else {
            return (text.components(separatedBy: "\r\n").first ?? "", "")
        }
        return (text.components(separatedBy: "\r\n").first ?? "",
                String(text[separator.upperBound...]))
    }

    // MARK: - isHeavyRoute (чистая функция)

    @Test("isHeavyRoute: POST тяжёлый; тяжёлые чтения; обычные чтения — нет")
    func heavyRouteClassification() {
        #expect(MyCoderAPIServer.isHeavyRoute(method: "POST", path: "/api/actions") == true)
        #expect(MyCoderAPIServer.isHeavyRoute(method: "POST", path: "/api/send") == true)
        for read in ["/api/inspect", "/api/scroll", "/api/screenshot"] {
            #expect(MyCoderAPIServer.isHeavyRoute(method: "GET", path: read) == true)
            #expect(MyCoderAPIServer.isHeavyRoute(method: "GET", path: "\(read)/") == false,
                    "точное совпадение пути — лишний слэш уже другой маршрут")
        }
        #expect(MyCoderAPIServer.isHeavyRoute(method: "GET", path: "/api/actions") == false)
        #expect(MyCoderAPIServer.isHeavyRoute(method: "GET", path: "/api/providers") == false)
        // Служебное: stop() до start — no-op без падения.
        server.stop()
    }

    // MARK: - HTTP end-to-end

    @Test("HTTP: GET маршруты — 200 + JSON (таблица роутов читается)")
    func httpGetRoutes() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()

        for path in [
            "/api/actions",
            "/api/state",
            "/api/providers",
            "/api/chats",
            "/api/messages",
            "/api/webviews",
            "/api/inspect",
            "/api/debug/cursor",
            "/api/web-login-status",
            "/api/scroll?samples=3",
            "/api/screenshot",
            "/api/markdown-perf"
        ] {
            let response = try httpRoundTrip("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            #expect(response.statusLine.contains("200"), "GET \(path) → \(response.statusLine)")
            // Тело — JSON (или ошибка app-not-ready, всё равно JSON).
            let parsed = try JSONSerialization.jsonObject(with: Data(response.body.utf8))
            #expect(parsed is [String: Any] || parsed is [Any], "\(path) body=\(response.body.prefix(120))")
        }
    }

    @Test("HTTP: неизвестный путь и метод — 404 через default")
    func httpNotFound() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()

        let unknown = try httpRoundTrip("GET /api/no-such-route HTTP/1.1\r\nHost: x\r\n\r\n")
        #expect(unknown.statusLine.contains("404"))
        #expect(!unknown.body.isEmpty)

        // Метод не из таблицы (PUT) — тоже default.
        let badMethod = try httpRoundTrip("PUT /api/actions HTTP/1.1\r\nHost: x\r\n\r\n")
        #expect(badMethod.statusLine.contains("404"))
    }

    @Test("HTTP: мусорная строка запроса — default-ветка без падения")
    func httpGarbageRequestLine() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        // Строка без пробелов: parts.count == 1 → метод = вся строка,
        // путь = "/" — маршрут не находится → 404.
        let response = try httpRoundTrip("garbage-line\r\n\r\n")
        #expect(response.statusLine.contains("404") || response.statusLine.contains("400"))
    }

    @Test("HTTP: Content-Length разобран (регистр имени + тело в GET)")
    func httpContentLengthParsed() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        // Имя заголовка в нижнем регистре + непустое тело у GET:
        // ветка разбора contentLength + извлечение body.
        let withBody = try httpRoundTrip(
            "GET /api/actions HTTP/1.1\r\nHost: x\r\ncontent-length: 5\r\n\r\nhello")
        #expect(withBody.statusLine.contains("200"))
        #expect(withBody.body.contains("count") || withBody.body.contains("error"))
        // Значение-мусор → 0 (запрос без тела всё равно обрабатывается).
        let garbageLength = try httpRoundTrip(
            "GET /api/actions HTTP/1.1\r\nHost: x\r\nContent-Length: abc\r\n\r\n")
        #expect(garbageLength.statusLine.contains("200"))
    }

    @Test("HTTP: запрос частями (накопление буфера до полного заголовка+тела)")
    func httpAccumulatesChunks() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        // Заголовок и тело приходят разными записями: сервер копит буфер,
        // пока не наберёт content-length.
        let response = try httpRoundTrip(
            "GET /api/actions HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhello",
            chunks: 4)
        #expect(response.statusLine.contains("200"))
    }

    @Test("HTTP: тело >4MB — 413")
    func httpPayloadTooLarge() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        let big = String(repeating: "x", count: 4 * 1024 * 1024 + 1024)
        let response = try httpRoundTrip(
            "GET /api/actions HTTP/1.1\r\nHost: x\r\nContent-Length: \(big.count)\r\n\r\n" + big)
        #expect(response.statusLine.contains("413"))
        #expect(response.body.contains("exceeds 4 MB"))
    }

    @Test("HTTP: POST — только read-only маршруты (scroll/markdown-perf/inspect)")
    func httpSafePostRoutes() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        for (path, body) in [
            ("/api/scroll", #"{"action":"toTop"}"#),        // нет окна → ошибка, но 200
            ("/api/markdown-perf/reset", "{}"),               // сброс статистики
            ("/api/inspect", #"{"probe":"chat"}"#)            // диагностика чтения
        ] {
            let response = try httpRoundTrip(
                "POST \(path) HTTP/1.1\r\nHost: x\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body)
            #expect(response.statusLine.contains("200"), "\(path) → \(response.statusLine)")
        }
    }

    @Test("HTTP: неполный запрос с закрытием соединения — cancel без ответа")
    func httpIncompleteRequestClosed() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        // Заголовок без разделителя и сразу полу-закрытие: isComplete →
        // cancel, клиент видит EOF без ответа.
        let response = try httpRoundTrip("GET /api/actions HTTP/1.1\r\nHost: x", closeWrite: true)
        #expect(response.statusLine.isEmpty, "ответа быть не должно, EOF: \(response.statusLine)")
    }

    @Test("HTTP: POST — все маршруты таблицы диспатчатся (state-guard → ошибка)")
    func httpAllPostRoutes() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        // Весь стол POST в routeRequest: каждый хендлер в нашем процессе
        // (app state == nil) отвечает guard'ом «app not ready»/«message
        // required» — диспатч покрыт, сайд-эффектов нет (проверено:
        // все хендлеры начинаются с mainRead-guard'а, 2026-11-19).
        for (path, body) in [
            ("/api/action", #"{"action":"session.new","params":{}}"#),
            ("/api/send", #"{"message":"hi"}"#),
            ("/api/select", #"{"chatId":"c1"}"#),
            ("/api/refresh-models", "{}"),
            ("/api/evaluate", #"{"script":"1+1"}"#),
            ("/api/save-session", #"{"sessionId":"s1"}"#),
            ("/api/discover-models", "{}"),
            ("/api/add-account", #"{"providerId":"p1"}"#),
            ("/api/add-vendor", #"{"vendor":"kimi"}"#),
            ("/api/web-login-check", #"{"providerId":"p1"}"#),
            ("/api/open-login", #"{"providerId":"p1"}"#),
            ("/api/send-and-wait", #"{"message":"hi","timeoutSec":1}"#),
            ("/api/update-provider-url", #"{"providerId":"p1","url":"https://x"}"#),
            ("/api/set-web-model", #"{"providerId":"p1","model":"k2"}"#),
            ("/api/context-preview", #"{"message":"hi"}"#)
        ] {
            let response = try httpRoundTrip(
                "POST \(path) HTTP/1.1\r\nHost: x\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body)
            #expect(response.statusLine.contains("200"), "\(path) → \(response.statusLine)")
            let parsed = try JSONSerialization.jsonObject(with: Data(response.body.utf8))
            #expect(parsed is [String: Any], "\(path) body=\(response.body.prefix(120))")
        }
    }

    @Test("HTTP: start повторно — guard listener != nil (no-op)")
    func httpStartIdempotent() throws {
        defer { server.stop() }
        guard portFreeNow(timeout: 1) else {
            // Реальный myCoder занял порт между gate'ом и тестом — пропускаем
            // (запросы ушли бы в живое приложение).
            return
        }
        server.start(port: MyCoderAPIServerHTTPTests.testPort)
        try waitUntilReady()
        server.start(port: MyCoderAPIServerHTTPTests.testPort) // второй вызов — ранний возврат по guard
        let response = try httpRoundTrip("GET /api/actions HTTP/1.1\r\nHost: x\r\n\r\n")
        #expect(response.statusLine.contains("200"))
    }
}
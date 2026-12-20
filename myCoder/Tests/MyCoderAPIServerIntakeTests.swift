import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
import MyCoderTestSupport

/// Книга, п. 8.3: приём запроса локального API без сетевого listener.
///
/// `intakeRequest` — тот же шаг, который выполняет приём соединения: он
/// решает по байтам запроса, отказать (`.reject`), дочитать
/// (`.needMoreData`) или отдать в роутер (`.route`). Тесты прогоняют через
/// него DNS-rebinding (чужой Host), кросс-сайтовый запрос (чужой Origin),
/// неверный порт, Host без порта и разрешённые локальные варианты и
/// проверяют, что отклонённый запрос не доходит до обработчика.
@Suite("MyCoderAPIServer — приём запроса до роутера (Host/Origin/токен)")
struct MyCoderAPIServerIntakeTests {

    private static let token = "intake-token-\(UUID().uuidString)"
    /// Порт «слушателя»: сокет не открывается, число только сверяется с Host/Origin.
    private static let port = 41234

    /// Сервер с известным токеном; listener не запускается.
    ///
    /// - Input: нет.
    /// - Output: новый `MyCoderAPIServer` с `apiToken = token`.
    /// - What: отдельный экземпляр на тест — чужие suite'ы его не видят.
    /// - Dependencies: `MyCoderAPIServer`.
    private static func makeServer() -> MyCoderAPIServer {
        let server = MyCoderAPIServer()
        server.apiToken = token
        return server
    }

    /// Байты запроса: строки заголовков, пустая строка и тело.
    ///
    /// - Input: `lines` — строка запроса и заголовки без `\r\n`; `body` — тело.
    /// - Output: запрос целиком, как его накопил бы приём.
    /// - What: склеивает строки через `\r\n` и добавляет разделитель `\r\n\r\n`.
    /// - Dependencies: нет.
    private static func raw(_ lines: [String], body: String = "") -> Data {
        Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    /// Строка статуса отказа.
    ///
    /// - Input: итог `intakeRequest`.
    /// - Output: строка статуса (`HTTP/1.1 403 Forbidden`) для `.reject`, иначе nil.
    /// - What: nil для `.route` и `.needMoreData` — тест отказа на них падает.
    /// - Dependencies: нет.
    private static func rejection(_ intake: APIRequestIntake) -> String? {
        guard case .reject(let response) = intake else { return nil }
        return response.components(separatedBy: "\r\n").first
    }

    /// Прогоняет буфер так же, как приём соединения.
    ///
    /// - Input: сервер и накопленные байты.
    /// - Output: ответ: текст отказа, ответ маршрута или nil, если данных не хватает.
    /// - What: `.reject` — ответ без роутера; `.route` — `performRoutedRequest` (наблюдатель + `routeRequest`).
    /// - Dependencies: `intakeRequest`, `performRoutedRequest`.
    private static func serve(_ server: MyCoderAPIServer, _ buffer: Data) async -> String? {
        switch server.intakeRequest(buffer, serverPort: port) {
        case .needMoreData:
            return nil
        case .reject(let response):
            return response
        case .route(let request):
            return await server.performRoutedRequest(request)
        }
    }

    /// Отклоняемые запросы: название, строки заголовков и ожидаемый код.
    private static var rejectedCases: [(name: String, lines: [String], code: String)] {
        let own = "Host: 127.0.0.1:\(port)"
        let auth = "X-MyCoder-Token: \(token)"
        let other = port + 1
        return [
            ("rebinding: чужое имя с портом", ["GET /api/state HTTP/1.1", "Host: evil.example:\(port)", auth], "403"),
            ("rebinding: чужое имя без порта", ["GET /api/state HTTP/1.1", "Host: evil.example", auth], "403"),
            ("неверный порт", ["GET /api/state HTTP/1.1", "Host: 127.0.0.1:\(other)", auth], "403"),
            ("Host без порта", ["GET /api/state HTTP/1.1", "Host: localhost", auth], "403"),
            ("чужой Origin", ["POST /api/action HTTP/1.1", own, "Origin: https://evil.example", auth], "403"),
            ("Origin null", ["POST /api/action HTTP/1.1", own, "Origin: null", auth], "403"),
            ("Origin другого порта", ["GET /api/state HTTP/1.1", own, "Origin: http://127.0.0.1:\(other)", auth], "403"),
            ("нет Host", ["GET /api/state HTTP/1.1", auth], "400"),
            ("два Host", ["GET /api/state HTTP/1.1", own, "Host: evil.example", auth], "400"),
            ("чужой Host раньше токена", ["POST /api/action HTTP/1.1", "Host: evil.example:\(port)"], "403"),
            ("нет токена", ["GET /api/state HTTP/1.1", own], "401"),
            ("отрицательная длина", ["POST /api/action HTTP/1.1", own, auth, "Content-Length: -5"], "400"),
        ]
    }

    @Test("Отклонённые варианты дают ответ отказа, а не .route")
    func rejectedVariantsNeverRoute() {
        let server = Self.makeServer()
        for testCase in Self.rejectedCases {
            let intake = server.intakeRequest(Self.raw(testCase.lines), serverPort: Self.port)
            let statusLine = Self.rejection(intake)
            #expect(statusLine?.contains(" \(testCase.code) ") == true, "\(testCase.name): \(intake)")
        }
    }

    @Test("Отклонённый запрос не вызывает обработчик; разрешённый — вызывает")
    func rejectedRequestDoesNotReachHandler() async {
        let server = Self.makeServer()
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        for testCase in Self.rejectedCases {
            let response = await Self.serve(server, Self.raw(testCase.lines))
            #expect(response?.hasPrefix("HTTP/1.1 \(testCase.code) ") == true, "\(testCase.name): \(response ?? "nil")")
        }
        #expect(routed.value.isEmpty, "отклонённые запросы дошли до роутера: \(routed.value)")

        let allowed = Self.raw(["GET /api/actions HTTP/1.1", "Host: 127.0.0.1:\(Self.port)", "X-MyCoder-Token: \(Self.token)"])
        let response = await Self.serve(server, allowed)
        #expect(response?.hasPrefix("HTTP/1.1 200 ") == true, "\(response ?? "nil")")
        #expect(routed.value == ["/api/actions"])
    }

    @Test("Разрешённые локальные варианты доходят до .route с разобранным запросом")
    func allowedLocalVariantsRoute() {
        let server = Self.makeServer()
        let expected = APIParsedRequest(method: "POST", path: "/api/scroll", query: "samples=3", body: "hello")
        for authority in ["127.0.0.1:\(Self.port)", "localhost:\(Self.port)", "LocalHost:\(Self.port)", "[::1]:\(Self.port)"] {
            for origin in [nil, "http://\(authority)", "http://127.0.0.1:\(Self.port)"] {
                for auth in ["X-MyCoder-Token: \(Self.token)", "Authorization: Bearer \(Self.token)"] {
                    var lines = ["POST /api/scroll?samples=3 HTTP/1.1", "Host: \(authority)", auth, "Content-Length: 5"]
                    if let origin { lines.append("Origin: \(origin)") }
                    let intake = server.intakeRequest(Self.raw(lines, body: "hello, world"), serverPort: Self.port)
                    #expect(intake == .route(expected), "Host \(authority) Origin \(origin ?? "-"): \(intake)")
                }
            }
        }
    }

    @Test("Сервер на 80: Host и Origin без порта — свои")
    func portlessAllowedOnlyOnDefaultPort() {
        let server = Self.makeServer()
        let lines = ["GET /api/actions HTTP/1.1", "Host: 127.0.0.1", "Origin: http://127.0.0.1", "X-MyCoder-Token: \(Self.token)"]
        let expected = APIParsedRequest(method: "GET", path: "/api/actions", query: "", body: "")
        #expect(server.intakeRequest(Self.raw(lines), serverPort: 80) == .route(expected))
        #expect(Self.rejection(server.intakeRequest(Self.raw(lines), serverPort: Self.port))?.contains(" 403 ") == true)
    }

    @Test("Неполный запрос: читать дальше; чужой Host отклоняется, не дожидаясь тела")
    func incompleteRequests() {
        let server = Self.makeServer()
        let auth = "X-MyCoder-Token: \(Self.token)"
        let partialHeader = Data("GET /api/actions HTTP/1.1\r\nHost: 127.0.0.1:\(Self.port)\r\n".utf8)
        #expect(server.intakeRequest(partialHeader, serverPort: Self.port) == .needMoreData)

        let shortBody = Self.raw(["POST /api/action HTTP/1.1", "Host: 127.0.0.1:\(Self.port)", auth, "Content-Length: 10"],
                                 body: "abc")
        #expect(server.intakeRequest(shortBody, serverPort: Self.port) == .needMoreData)

        let foreignShortBody = Self.raw(["POST /api/action HTTP/1.1", "Host: evil.example:\(Self.port)", auth,
                                         "Content-Length: 1000"])
        #expect(Self.rejection(server.intakeRequest(foreignShortBody, serverPort: Self.port))?.contains(" 403 ") == true)
    }

    @Test("Буфер больше 4 МБ — 413 до разбора заголовков")
    func oversizedBufferRejected() {
        let server = Self.makeServer()
        let huge = Data(repeating: UInt8(ascii: "x"), count: MyCoderAPIServer.maxRequestBytes + 1)
        #expect(Self.rejection(server.intakeRequest(huge, serverPort: Self.port))?.contains(" 413 ") == true)
    }

    @Test("Срез Data с ненулевым началом разбирается так же")
    func dataSliceWithOffset() {
        let server = Self.makeServer()
        let request = Self.raw(["POST /api/action HTTP/1.1", "Host: 127.0.0.1:\(Self.port)",
                                "X-MyCoder-Token: \(Self.token)", "Content-Length: 2"], body: "{}")
        let slice = (Data("junk".utf8) + request).dropFirst(4)
        #expect(slice.startIndex == 4)
        let expected = APIParsedRequest(method: "POST", path: "/api/action", query: "", body: "{}")
        #expect(server.intakeRequest(slice, serverPort: Self.port) == .route(expected))
    }

    @Test("Строка запроса: метод, путь, query; мусор — метод с путём /")
    func requestLineParsing() {
        let full = MyCoderAPIServer.parseRequestLine("GET /api/scroll?samples=3&x=1 HTTP/1.1\r\nHost: a")
        #expect(full.method == "GET")
        #expect(full.path == "/api/scroll")
        #expect(full.query == "samples=3&x=1")
        let garbage = MyCoderAPIServer.parseRequestLine("garbage-line\r\nHost: a")
        #expect(garbage.method == "garbage-line")
        #expect(garbage.path == "/")
        #expect(garbage.query == "")
    }
}

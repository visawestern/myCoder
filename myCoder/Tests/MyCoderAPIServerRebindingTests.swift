import Foundation
import Network
import Testing
@testable import myCoder
@testable import MyCoderUI
import MyCoderTestSupport

/// Аудит 8.3: локальный REST API (127.0.0.1:8766) и DNS-rebinding.
///
/// Страница злоумышленника `http://evil.example:8766` после перепривязки
/// DNS на 127.0.0.1 ходит к API «со своего же origin»: браузер шлёт
/// `Host: evil.example:8766`. Кросс-сайтовый запрос прямо на 127.0.0.1 несёт
/// `Origin` чужого сайта. Оба отклоняются до токена и до роутера: 403
/// (нет/повтор `Host` — 400). Обычные клиенты (curl, URLSession) шлют
/// `Host: 127.0.0.1:<порт>` без `Origin` и работают как раньше. `Host` без
/// порта означает :80 и на нестандартном порту отклоняется.
@Suite("MyCoderAPIServer — защита от DNS-rebinding (Host/Origin)")
struct MyCoderAPIServerRebindingTests {

    private static let token = "rebinding-token-\(UUID().uuidString)"

    // MARK: - чистая логика

    /// Заголовки запроса с заданными строками после строки запроса.
    ///
    /// - Input: строки заголовков без `\r\n`.
    /// - Output: текст заголовков (как его видит сервер — без пустой строки-разделителя).
    /// - What: склеивает строку запроса и заголовки через `\r\n`.
    /// - Dependencies: нет.
    private static func header(_ lines: String...) -> String {
        (["GET /api/actions HTTP/1.1"] + lines).joined(separator: "\r\n")
    }

    @Test("Host: loopback с портом сервера — пропускается")
    func loopbackHostsAllowed() {
        let port = 41234
        for host in ["127.0.0.1:\(port)", "localhost:\(port)", "LOCALHOST:\(port)", "[::1]:\(port)"] {
            #expect(MyCoderAPIServer.checkRequestOrigin(header: Self.header("Host: \(host)"), serverPort: port) == .allowed,
                    "Host: \(host)")
        }
        // Регистр имени заголовка не важен.
        #expect(MyCoderAPIServer.checkRequestOrigin(header: Self.header("host:127.0.0.1:\(port)"), serverPort: port) == .allowed)
    }

    @Test("Host: чужое имя, чужой порт или кривая запись → foreignHost")
    func foreignHostsRejected() {
        let port = 41234
        for host in ["evil.example", "evil.example:\(port)", "127.0.0.1:\(port + 1)", "localhost:80",
                     "127.0.0.1:", "127.0.0.1:+\(port)", "127.0.0.1:0\(port)00", "localhost.:\(port)",
                     "127.0.0.1.evil.example:\(port)", "user@127.0.0.1:\(port)", "::1", "[::1]x",
                     "[::1]:\(port + 1)", "127.0.0.1:\(port)/path", "127.0.0.2:\(port)", "0.0.0.0:\(port)",
                     // Без порта — это :80 (RFC 9110 §7.2), то есть не наш слушатель.
                     "127.0.0.1", "localhost", "[::1]"] {
            #expect(MyCoderAPIServer.checkRequestOrigin(header: Self.header("Host: \(host)"), serverPort: port) == .foreignHost,
                    "Host: \(host)")
        }
        // Слушатель ещё без порта: явный порт, даже штатный, не может совпасть.
        let production = MyCoderAPIServer.fixedPort
        #expect(MyCoderAPIServer.checkRequestOrigin(
            header: Self.header("Host: 127.0.0.1:\(production)"), serverPort: 0) == .foreignHost)
    }

    @Test("Host: нет, пустой или повторён → malformedHost")
    func malformedHostRejected() {
        let port = 41234
        #expect(MyCoderAPIServer.checkRequestOrigin(header: Self.header(), serverPort: port) == .malformedHost)
        #expect(MyCoderAPIServer.checkRequestOrigin(header: Self.header("Host: "), serverPort: port) == .malformedHost)
        #expect(MyCoderAPIServer.checkRequestOrigin(
            header: Self.header("Host: 127.0.0.1:\(port)", "Host: evil.example"), serverPort: port) == .malformedHost)
    }

    @Test("Origin: только сам сервер; чужой сайт, null, https, другой порт, повтор → foreignOrigin")
    func originChecked() {
        let port = 41234
        let host = "Host: 127.0.0.1:\(port)"
        for origin in ["http://127.0.0.1:\(port)", "http://localhost:\(port)", "HTTP://[::1]:\(port)"] {
            #expect(MyCoderAPIServer.checkRequestOrigin(header: Self.header(host, "Origin: \(origin)"), serverPort: port) == .allowed,
                    "Origin: \(origin)")
        }
        for origin in ["https://evil.example", "http://evil.example:\(port)", "null", "",
                       "https://127.0.0.1:\(port)", "http://127.0.0.1:\(port + 1)", "http://127.0.0.1",
                       "http://127.0.0.1:\(port)/", "file://"] {
            #expect(MyCoderAPIServer.checkRequestOrigin(header: Self.header(host, "Origin: \(origin)"), serverPort: port) == .foreignOrigin,
                    "Origin: \(origin)")
        }
        #expect(MyCoderAPIServer.checkRequestOrigin(
            header: Self.header(host, "Origin: http://127.0.0.1:\(port)", "Origin: https://evil.example"),
            serverPort: port) == .foreignOrigin)
        // Сервер на 80: браузер пишет свой origin без порта.
        #expect(MyCoderAPIServer.checkRequestOrigin(
            header: Self.header("Host: 127.0.0.1", "Origin: http://127.0.0.1"), serverPort: 80) == .allowed)
    }

    @Test("Таблица checkRequestTarget: Host, Origin и порт вместе")
    func requestTargetTable() {
        let port = 41234
        let own = "127.0.0.1:\(port)"
        let cases: [(hosts: [String], origins: [String], serverPort: Int, expected: APIRequestOriginCheck)] = [
            ([own], [], port, .allowed),
            (["localhost:\(port)"], ["http://localhost:\(port)"], port, .allowed),
            (["[::1]:\(port)"], ["http://127.0.0.1:\(port)"], port, .allowed),
            (["127.0.0.1"], [], 80, .allowed),
            (["localhost"], ["http://localhost"], 80, .allowed),
            ([], [], port, .malformedHost),
            ([""], [], port, .malformedHost),
            ([own, own], [], port, .malformedHost),
            (["evil.example:\(port)"], [], port, .foreignHost),
            (["evil.example:\(port)"], ["http://evil.example:\(port)"], port, .foreignHost),
            (["127.0.0.1:\(port + 1)"], [], port, .foreignHost),
            (["127.0.0.1"], [], port, .foreignHost),
            (["127.0.0.1:80"], [], 80, .allowed),
            ([own], ["https://evil.example"], port, .foreignOrigin),
            ([own], ["null"], port, .foreignOrigin),
            ([own], ["https://127.0.0.1:\(port)"], port, .foreignOrigin),
            ([own], ["http://127.0.0.1"], port, .foreignOrigin),
            ([own], ["http://127.0.0.1:\(port + 1)"], port, .foreignOrigin),
            ([own], ["http://127.0.0.1:\(port)", "http://127.0.0.1:\(port)"], port, .foreignOrigin),
        ]
        for testCase in cases {
            let actual = MyCoderAPIServer.checkRequestTarget(
                hosts: testCase.hosts, origins: testCase.origins, serverPort: testCase.serverPort)
            #expect(actual == testCase.expected,
                    "Host \(testCase.hosts) Origin \(testCase.origins) порт \(testCase.serverPort) → \(actual)")
        }
    }

    @Test("Ответы отказа: 403 для чужих Host/Origin, 400 для кривого Host, JSON с длиной")
    func rejectionResponses() throws {
        let server = MyCoderAPIServer()
        let cases: [(APIRequestOriginCheck, String)] = [
            (.foreignHost, "403"), (.foreignOrigin, "403"), (.malformedHost, "400")
        ]
        for (check, status) in cases {
            let response = server.originRejectedResponse(check)
            #expect(response.hasPrefix("HTTP/1.1 \(status) "), "\(check): \(response)")
            let body = String(response.components(separatedBy: "\r\n\r\n").last ?? "")
            #expect(response.contains("Content-Length: \(body.utf8.count)\r\n"))
            let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
            #expect(json?["ok"] as? Bool == false)
            #expect((json?["error"] as? String)?.isEmpty == false)
        }
    }

    // MARK: - реальный listener на порту 0

    @Test("HTTP: Host: evil.example с верным токеном → 403, роутер не вызван")
    func rebindingHostRejectedOverListener() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        for host in ["evil.example", "evil.example:\(port)"] {
            let response = try await roundTrip(port: port,
                "GET /api/actions HTTP/1.1\r\nHost: \(host)\r\nX-MyCoder-Token: \(Self.token)\r\n\r\n")
            #expect(response.statusLine.contains("403"), "Host: \(host) → \(response.statusLine)")
            #expect(response.body.contains("forbidden Host"))
        }
        // Мутирующий POST тоже не исполняется.
        let body = #"{"action":"session.new"}"#
        let post = try await roundTrip(port: port,
            "POST /api/action HTTP/1.1\r\nHost: evil.example:\(port)\r\nX-MyCoder-Token: \(Self.token)\r\n" +
            "Content-Length: \(body.utf8.count)\r\n\r\n" + body)
        #expect(post.statusLine.contains("403"), "status=\(post.statusLine)")
        #expect(routed.value.isEmpty, "отклонённый запрос не должен попасть в роутер: \(routed.value)")
    }

    @Test("HTTP: Origin: https://evil.example с верным токеном и loopback-Host → 403")
    func browserOriginRejectedOverListener() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        let response = try await roundTrip(port: port,
            "GET /api/state HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: https://evil.example\r\n" +
            "X-MyCoder-Token: \(Self.token)\r\n\r\n")
        #expect(response.statusLine.contains("403"), "status=\(response.statusLine)")
        #expect(response.body.contains("forbidden Origin"))
        #expect(routed.value.isEmpty)
    }

    @Test("HTTP: без Host → 400, до роутера")
    func missingHostRejectedOverListener() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        let response = try await roundTrip(port: port,
            "GET /api/actions HTTP/1.1\r\nX-MyCoder-Token: \(Self.token)\r\n\r\n")
        #expect(response.statusLine.contains("400"), "status=\(response.statusLine)")
        #expect(routed.value.isEmpty)
    }

    @Test("HTTP: обычный запрос на 127.0.0.1 с токеном работает (сырой и URLSession)")
    func loopbackRequestStillWorks() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        let raw = try await roundTrip(port: port,
            "GET /api/actions HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-MyCoder-Token: \(Self.token)\r\n\r\n")
        #expect(raw.statusLine.contains("200"), "status=\(raw.statusLine)")
        let ownOrigin = try await roundTrip(port: port,
            "GET /api/actions HTTP/1.1\r\nHost: localhost:\(port)\r\nOrigin: http://localhost:\(port)\r\n" +
            "X-MyCoder-Token: \(Self.token)\r\n\r\n")
        #expect(ownOrigin.statusLine.contains("200"), "status=\(ownOrigin.statusLine)")

        // URLSession сам ставит `Host: 127.0.0.1:<порт>` — как curl и скрипты.
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/actions")!)
        request.timeoutInterval = 10
        request.setValue(Self.token, forHTTPHeaderField: MyCoderAPIToken.headerName)
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(routed.value == ["/api/actions", "/api/actions", "/api/actions"])
    }

    // MARK: - helpers

    /// Поднимает сервер на порту 0 и ждёт выданный ОС порт.
    ///
    /// - Input: нет.
    /// - Output: сервер с токеном `token` и его фактический порт.
    /// - What: `start(port: 0)` + опрос `boundPort()` каждые 20 мс не дольше 5 с; иначе ошибка, а не вечное ожидание.
    /// - Dependencies: `MyCoderAPIServer.start`, `boundPort`.
    private func startServer() async throws -> (MyCoderAPIServer, UInt16) {
        let server = MyCoderAPIServer()
        server.lightRoutePriority = .userInitiated
        server.apiToken = Self.token
        server.start(port: 0)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let port = server.boundPort() { return (server, port) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        server.stop()
        throw CancellationError()
    }

    /// Сырой HTTP-обмен одним соединением.
    ///
    /// - Input: порт и полный текст запроса (заголовки задаёт тест — в этом смысл проверки).
    /// - Output: строка статуса и тело ответа.
    /// - What: блокирующий клиент на отдельной очереди: соединение ≤ 10 с, ответ ≤ 30 с; сервер закрывает соединение после ответа.
    /// - Dependencies: `NWConnection`.
    private func roundTrip(port: UInt16, _ request: String) async throws -> (statusLine: String, body: String) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "rebinding-http-client", qos: .userInitiated).async {
                let connection = NWConnection(
                    to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!), using: .tcp)
                let ready = DispatchSemaphore(value: 0)
                connection.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
                connection.start(queue: DispatchQueue(label: "rebinding-http-conn"))
                guard ready.wait(timeout: .now() + 10) == .success else {
                    connection.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let sent = DispatchSemaphore(value: 0)
                connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in sent.signal() })
                _ = sent.wait(timeout: .now() + 10)
                let received = SendableBox<Data>(Data())
                let done = DispatchSemaphore(value: 0)
                func readMore() {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { chunk, _, isComplete, _ in
                        if let chunk, !chunk.isEmpty { received.mutate { $0.append(chunk) } }
                        if isComplete || (chunk?.isEmpty ?? true) { done.signal(); return }
                        readMore()
                    }
                }
                readMore()
                _ = done.wait(timeout: .now() + 30)
                connection.cancel()
                let text = String(decoding: received.value, as: UTF8.self)
                let status = text.components(separatedBy: "\r\n").first ?? ""
                let body = text.range(of: "\r\n\r\n").map { String(text[$0.upperBound...]) } ?? ""
                continuation.resume(returning: (status, body))
            }
        }
    }
}

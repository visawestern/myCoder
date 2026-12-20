import Foundation
import Network
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Аудит C1 + C4: отрицательный `Content-Length` и обязательный токен
/// локального REST API.
///
/// C1: `Content-Length: -5` раньше проходил `available >= contentLength`, и
/// `buffer[bodyStart..<(bodyStart - 5)]` ронял процесс — любой локальный
/// клиент мог убить приложение. Теперь разбор возвращает -1, а приём
/// отвечает 400 и диапазон не строит.
///
/// C4: без аутентификации любая веб-страница могла POST'ом (CSRF) выполнить
/// мутирующее действие. Теперь каждый запрос несёт `X-MyCoder-Token` или
/// `Authorization: Bearer`; иначе 401 без побочных эффектов.
@Suite("MyCoderAPIServer — токен API и отрицательный Content-Length", .serialized)
struct MyCoderAPIServerAuthTests {

    private static let token = "test-token-\(UUID().uuidString)"

    /// Фактический порт сервера, запущенного на порту 0.
    ///
    /// - Input: сервер после `start(port: 0)`.
    /// - Output: порт, выданный ОС (уникален — не делится с другими процессами прогона).
    /// - What: опрашивает `boundPort()` каждые 20 мс не дольше 5 с; иначе ошибка, а не вечное ожидание.
    /// - Dependencies: `MyCoderAPIServer.boundPort`.
    private static func waitBoundPort(_ server: MyCoderAPIServer) throws -> UInt16 {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let port = server.boundPort() { return port }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw CancellationError()
    }

    // MARK: - C1: разбор Content-Length

    @Test("Content-Length: отрицательное число → -1, нечисло/отсутствие → 0")
    func negativeContentLengthIsMinusOne() {
        #expect(MyCoderAPIServer.contentLength(in: "POST / HTTP/1.1\r\nContent-Length: -5\r\n\r\n") == -1)
        #expect(MyCoderAPIServer.contentLength(in: "POST / HTTP/1.1\r\ncontent-length:-1\r\n\r\n") == -1)
        #expect(MyCoderAPIServer.contentLength(in: "POST / HTTP/1.1\r\nContent-Length: -999999\r\n\r\n") == -1)
        #expect(MyCoderAPIServer.contentLength(in: "POST / HTTP/1.1\r\nContent-Length: abc\r\n\r\n") == 0)
        #expect(MyCoderAPIServer.contentLength(in: "POST / HTTP/1.1\r\n\r\n") == 0)
        #expect(MyCoderAPIServer.contentLength(in: "POST / HTTP/1.1\r\nContent-Length: 0\r\n\r\n") == 0)
    }

    @Test("HTTP: Content-Length: -5 → 400, процесс жив, следующий запрос — 200")
    func negativeContentLengthOverRealListenerReturns400() async throws {
        let (server, port) = try startServer()
        defer { server.stop() }
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        let bad = try await roundTrip(port: port,
            "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-MyCoder-Token: \(Self.token)\r\nContent-Length: -5\r\n\r\n" +
            #"{"action":"session.new"}"#)
        #expect(bad.statusLine.contains("400"), "status=\(bad.statusLine)")
        #expect(bad.body.contains("Content-Length"))

        // Сервер не упал и продолжает обслуживать.
        let ok = try await roundTrip(port: port,
            "GET /api/actions HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-MyCoder-Token: \(Self.token)\r\n\r\n")
        #expect(ok.statusLine.contains("200"), "status=\(ok.statusLine)")
        let seen = routed.value
        #expect(seen == ["/api/actions"], "запрос с -5 не должен дойти до роутера: \(seen)")
    }

    // MARK: - C4: проверка токена (чистая логика)

    @Test("Токен: X-MyCoder-Token и Bearer принимаются, прочее — нет")
    func headerAuthorizationLogic() {
        let t = "abc123"
        func h(_ extra: String) -> String { "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\(extra)\r\n" }
        #expect(MyCoderAPIServer.isAuthorized(header: h("X-MyCoder-Token: abc123\r\n"), expected: t))
        #expect(MyCoderAPIServer.isAuthorized(header: h("x-mycoder-token:abc123\r\n"), expected: t))
        #expect(MyCoderAPIServer.isAuthorized(header: h("Authorization: Bearer abc123\r\n"), expected: t))
        #expect(MyCoderAPIServer.isAuthorized(header: h("authorization: bearer abc123\r\n"), expected: t))
        #expect(!MyCoderAPIServer.isAuthorized(header: h(""), expected: t))
        #expect(!MyCoderAPIServer.isAuthorized(header: h("X-MyCoder-Token: abc12\r\n"), expected: t))
        #expect(!MyCoderAPIServer.isAuthorized(header: h("X-MyCoder-Token: abc1234\r\n"), expected: t))
        #expect(!MyCoderAPIServer.isAuthorized(header: h("Authorization: Basic abc123\r\n"), expected: t))
        #expect(!MyCoderAPIServer.isAuthorized(header: h("X-MyCoder-Token: \r\n"), expected: t))
        // Пустой/отсутствующий ожидаемый токен — fail closed.
        #expect(!MyCoderAPIServer.isAuthorized(header: h("X-MyCoder-Token: \r\n"), expected: ""))
        #expect(!MyCoderAPIServer.isAuthorized(header: h("X-MyCoder-Token: abc\r\n"), expected: nil))
    }

    // MARK: - C4: файл токена

    @Test("Файл токена: создаётся 0600, 256 бит base64url, переиспользуется")
    func tokenFileCreatedPrivateAndReused() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-token-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let first = try MyCoderAPIToken.loadOrCreate(homeDirectory: home, environment: [:])
        let url = MyCoderAPIToken.fileURL(homeDirectory: home)
        #expect(url.path == home.appendingPathComponent(".mycoder/api-token").path)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        // 32 байта → 43 символа base64url без паддинга.
        #expect(first.count == 43, "token length=\(first.count)")
        #expect(first.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })

        let second = try MyCoderAPIToken.loadOrCreate(homeDirectory: home, environment: [:])
        #expect(second == first, "токен переиспользуется между запусками")

        // Права, ослабленные снаружи, восстанавливаются до 0600.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        _ = try MyCoderAPIToken.loadOrCreate(homeDirectory: home, environment: [:])
        let fixed = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((fixed[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Два новых токена различаются (случайность).
        #expect(MyCoderAPIToken.generate() != MyCoderAPIToken.generate())
    }

    @Test("Файл токена: MYCODER_API_TOKEN переопределяет и файл не пишется")
    func envOverridesToken() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-token-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let value = try MyCoderAPIToken.loadOrCreate(
            homeDirectory: home, environment: ["MYCODER_API_TOKEN": "from-env"])
        #expect(value == "from-env")
        #expect(!FileManager.default.fileExists(atPath: MyCoderAPIToken.fileURL(homeDirectory: home).path))
    }

    // MARK: - C4: реальный listener

    @Test("HTTP: без токена и с неверным токеном → 401 JSON, действие не выполняется")
    func listenerRejectsMissingAndWrongToken() async throws {
        let (server, port) = try startServer()
        defer { server.stop() }
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        let body = #"{"action":"ceo.approval.resolve","params":{"approve":true}}"#
        let requests = [
            "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body,
            "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-MyCoder-Token: wrong\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body,
            "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer wrong\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body,
            "GET /api/state HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n",
            // Тело с отрицательной длиной без токена — тоже 401, без краша.
            "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: -5\r\n\r\n" + body
        ]
        for request in requests {
            let response = try await roundTrip(port: port, request)
            #expect(response.statusLine.contains("401"), "status=\(response.statusLine)")
            let json = try JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any]
            #expect(json?["ok"] as? Bool == false)
            #expect(json?["error"] as? String == "missing or invalid API token")
        }
        let seen = routed.value
        #expect(seen.isEmpty, "отклонённый запрос не должен попасть в роутер: \(seen)")
    }

    @Test("HTTP: верный токен (X-MyCoder-Token и Bearer) → 200, запрос маршрутизируется")
    func listenerAcceptsRightToken() async throws {
        let (server, port) = try startServer()
        defer { server.stop() }
        let routed = SendableBox<[String]>([])
        server.routeObserver = { _, path in routed.mutate { $0.append(path) } }

        let viaHeader = try await roundTrip(port: port,
            "GET /api/actions HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-MyCoder-Token: \(Self.token)\r\n\r\n")
        #expect(viaHeader.statusLine.contains("200"), "status=\(viaHeader.statusLine)")
        let viaBearer = try await roundTrip(port: port,
            "GET /api/actions HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        #expect(viaBearer.statusLine.contains("200"), "status=\(viaBearer.statusLine)")
        let seen = routed.value
        #expect(seen == ["/api/actions", "/api/actions"])
    }

    @Test("HTTP: токен не разрешился (nil) — fail closed, всё 401")
    func listenerFailsClosedWithoutToken() async throws {
        let server = MyCoderAPIServer()
        server.lightRoutePriority = .userInitiated
        server.apiTokenProvider = { nil }
        server.start(port: 0)
        defer { server.stop() }
        let port = try Self.waitBoundPort(server)
        try await waitUntilReady(port: port)
        let response = try await roundTrip(port: port,
            "GET /api/actions HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-MyCoder-Token: \r\n\r\n")
        #expect(response.statusLine.contains("401"), "status=\(response.statusLine)")
    }

    // MARK: - helpers

    private func startServer() throws -> (MyCoderAPIServer, UInt16) {
        let server = MyCoderAPIServer()
        server.lightRoutePriority = .userInitiated
        server.apiToken = Self.token
        server.start(port: 0)
        let port = try Self.waitBoundPort(server)
        try waitUntilReadyBlocking(port: port)
        return (server, port)
    }

    private func waitUntilReady(port: UInt16) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            DispatchQueue(label: "auth-ready").async {
                do { try self.waitUntilReadyBlocking(port: port); c.resume() } catch { c.resume(throwing: error) }
            }
        }
    }

    private func waitUntilReadyBlocking(port: UInt16) throws {
        for _ in 0..<60 {
            let semaphore = DispatchSemaphore(value: 0)
            var ok = false
            let connection = NWConnection(
                to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!), using: .tcp)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: ok = true; semaphore.signal()
                case .failed: semaphore.signal()
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "auth-ready-probe"))
            if semaphore.wait(timeout: .now() + 0.25) == .success, ok {
                connection.cancel()
                return
            }
            connection.cancel()
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw CancellationError()
    }

    private func roundTrip(port: UInt16, _ request: String) async throws -> (statusLine: String, body: String) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "auth-http-client", qos: .userInitiated).async {
                let connection = NWConnection(
                    to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!), using: .tcp)
                let ready = DispatchSemaphore(value: 0)
                connection.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
                connection.start(queue: DispatchQueue(label: "auth-http-conn"))
                guard ready.wait(timeout: .now() + 10) == .success else {
                    connection.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let sent = DispatchSemaphore(value: 0)
                connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in sent.signal() })
                _ = sent.wait(timeout: .now() + 10)
                var received = Data()
                let done = DispatchSemaphore(value: 0)
                func readMore() {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { chunk, _, isComplete, _ in
                        if let chunk, !chunk.isEmpty { received.append(chunk) }
                        if isComplete || (chunk?.isEmpty ?? true) { done.signal(); return }
                        readMore()
                    }
                }
                readMore()
                _ = done.wait(timeout: .now() + 60)
                connection.cancel()
                let text = String(decoding: received, as: UTF8.self)
                let status = text.components(separatedBy: "\r\n").first ?? ""
                let body = text.range(of: "\r\n\r\n").map { String(text[$0.upperBound...]) } ?? ""
                continuation.resume(returning: (status, body))
            }
        }
    }
}

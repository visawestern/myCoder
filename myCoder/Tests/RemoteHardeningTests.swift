import Foundation
import Testing
import CryptoKit
import Network
import Synchronization
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Регрессии аудита удалённого канала (порт 8767): падение на отрицательном
/// Content-Length, повтор перехваченного конверта, выравнивание/пустой payload
/// в шифре, ключ при повторном старте, перезапуск после сбоя листнера,
/// переподключение клиента, таймаут чтения запроса и HTTP-ошибки.
@Suite("Remote hardening — audit regressions", .serialized)
struct RemoteHardeningTests {

    // MARK: - C6: RemoteCipher

    @Test("C6: пустой payload переживает seal/open")
    func emptyPayloadRoundTrip() throws {
        let key = RemoteCipher.makeSessionKey()
        let envelope = try RemoteCipher.seal(Data(), key: key)
        #expect(try RemoteCipher.open(envelope, key: key) == Data())
    }

    @Test("C6: длина кадра читается из невыровненного среза Data")
    func lengthFromMisalignedSlice() {
        let storage = Data([0xAA, 0x00, 0x00, 0x01, 0x02, 0xBB, 0xCC])
        let slice = storage.dropFirst()   // начинается с нечётного адреса
        #expect(RemoteCipher.frameLength(slice) == 0x0000_0102)
    }

    @Test("C6: заявленная длина больше 64 МБ отвергается без аллокации")
    func oversizedDeclaredLengthIsRejected() throws {
        let key = RemoteCipher.makeSessionKey()
        var framed = Data([0xFF, 0xFF, 0xFF, 0xFF])
        framed.append(Data(repeating: 0x11, count: 8))
        let nonce = AES.GCM.Nonce()
        let box = try AES.GCM.seal(framed, using: SymmetricKey(data: key), nonce: nonce)
        let envelope = "v1.\(Data(nonce).base64EncodedString()).\((box.ciphertext + box.tag).base64EncodedString())"
        #expect(throws: RemoteCipher.CipherError.payloadTooLarge) {
            try RemoteCipher.open(envelope, key: key)
        }
    }

    // MARK: - M3: HTTP errors

    @Test("M3: 413 — Payload Too Large, сообщение экранировано в JSON")
    func errorReasonAndEscaping() throws {
        let server = MyCoderAPIServer()
        #expect(server.remoteError(413, "too big").hasPrefix("HTTP/1.1 413 Payload Too Large\r\n"))
        let text = server.remoteError(400, "bad \"quote\" \\ and\nnewline")
        let body = String(text.components(separatedBy: "\r\n\r\n").last ?? "")
        let object = try MyCoderAPIServer.jsonObject(Data(body.utf8))
        #expect(object["error"] as? String == "bad \"quote\" \\ and\nnewline")
        #expect(text.contains("Content-Length: \(body.utf8.count)\r\n"))
    }

    // MARK: - C1: negative Content-Length

    @Test("C1: отрицательный Content-Length даёт 400, сервер не падает")
    func negativeContentLengthReturns400() async throws {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        try server.startRemote(port: 0, sessionKey: RemoteCipher.makeSessionKey())
        defer { server.stopRemote() }
        let port = try await Self.listeningPort(server)

        let raw = "POST /api/remote/call HTTP/1.1\r\nHost: x\r\nContent-Length: -5\r\n\r\nabc"
        let answer = try await Self.rawExchange(port: port, send: Data(raw.utf8))
        #expect(answer.hasPrefix("HTTP/1.1 400"))

        // Сервер жив: следующий нормальный запрос обслуживается.
        let again = try await Self.rawExchange(port: port, send: Data(raw.utf8))
        #expect(again.hasPrefix("HTTP/1.1 400"))
    }

    // MARK: - C2: replay protection

    @Test("C2: тот же запечатанный конверт дважды — второй отвергнут, действие выполнено один раз")
    func replayedEnvelopeIsRejected() async throws {
        let (server, key, counter) = Self.makeCountingServer()
        defer { server.stopRemote() }
        let body = try Self.seal(["token": "t", "action": "app.state", "params": [:],
                                  "ts": Int(Date().timeIntervalSince1970),
                                  "nonce": Self.freshNonce()], key: key)
        let first = await server.routeRemoteRequest(method: "POST", body: body)
        #expect(first.hasPrefix("HTTP/1.1 200"))
        let second = await server.routeRemoteRequest(method: "POST", body: body)
        #expect(second.hasPrefix("HTTP/1.1 401"))
        #expect(second.contains("replay"))
        #expect(counter.value == 1)
    }

    @Test("C2: без ts/nonce вызов отвергается и ничего не исполняет")
    func missingFreshnessFieldsAreRejected() async throws {
        let (server, key, counter) = Self.makeCountingServer()
        defer { server.stopRemote() }
        let noTs = try Self.seal(["token": "t", "action": "app.state", "nonce": Self.freshNonce()], key: key)
        let noNonce = try Self.seal(["token": "t", "action": "app.state",
                                     "ts": Int(Date().timeIntervalSince1970)], key: key)
        #expect(await server.routeRemoteRequest(method: "POST", body: noTs).hasPrefix("HTTP/1.1 401"))
        #expect(await server.routeRemoteRequest(method: "POST", body: noNonce).hasPrefix("HTTP/1.1 401"))
        #expect(counter.value == 0)
    }

    @Test("C2: расхождение часов > 10 минут — ошибка называет clock skew и величину")
    func clockSkewIsRejected() async throws {
        let (server, key, counter) = Self.makeCountingServer()
        defer { server.stopRemote() }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        server.remoteRuntime.clock = { now }
        let stale = try Self.seal(["token": "t", "action": "app.state",
                                   "ts": 2_000_000_000 - 750, "nonce": Self.freshNonce()], key: key)
        let rejected = await server.routeRemoteRequest(method: "POST", body: stale)
        #expect(rejected.hasPrefix("HTTP/1.1 401"))
        #expect(rejected.contains("clock skew"))
        #expect(rejected.contains("750"))
        let inWindow = try Self.seal(["token": "t", "action": "app.state",
                                      "ts": 2_000_000_000 + 590, "nonce": Self.freshNonce()], key: key)
        #expect(await server.routeRemoteRequest(method: "POST", body: inWindow).hasPrefix("HTTP/1.1 200"))
        #expect(counter.value == 1)
    }

    @Test("C2: огромный или нечисловой ts отвергается без падения (F54)")
    func hugeTimestampDoesNotTrap() {
        let runtime = RemoteServerRuntime()
        let huge = runtime.freshnessRejection(for: ["ts": NSNumber(value: 1e300), "nonce": "n1"])
        #expect(huge?.contains("clock skew") == true)
        let nan = runtime.freshnessRejection(for: ["ts": NSNumber(value: Double.nan), "nonce": "n2"])
        #expect(nan == "replay protection: missing ts")
    }

    @Test("C2: кэш nonce ограничен и забывает записи только после окна")
    func nonceCacheExpiresAfterWindow() {
        let cache = RemoteReplayGuard(capacity: 3)
        let t0 = Date(timeIntervalSince1970: 1_000)
        #expect(cache.register("a", now: t0))
        #expect(!cache.register("a", now: t0.addingTimeInterval(RemoteReplayGuard.window)))
        #expect(cache.register("b", now: t0))
        #expect(cache.register("c", now: t0))
        #expect(!cache.register("d", now: t0), "переполненный кэш отказывает, а не забывает")
        let later = t0.addingTimeInterval(RemoteReplayGuard.retention + 1)
        #expect(cache.register("d", now: later))
    }

    // MARK: - R1: start twice

    @MainActor
    @Test("R1: повторный старт отдаёт тот же рабочий ключ и токен")
    func secondStartReturnsKeyInUse() async throws {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        defer { server.stopRemote() }
        let router = AppActionRouter.shared
        let first = try router.startRemoteServer(server: server, port: 0,
                                                 tokenStore: server.remoteTokenStore)
        let second = try router.startRemoteServer(server: server, port: 0,
                                                  tokenStore: server.remoteTokenStore)
        #expect(first["sessionKey"] as? String == second["sessionKey"] as? String)
        #expect(first["token"] as? String == second["token"] as? String)
        let key = try #require(Data(base64Encoded: second["sessionKey"] as? String ?? ""))
        let body = try Self.seal(["token": "t", "action": "app.state",
                                  "ts": Int(Date().timeIntervalSince1970),
                                  "nonce": Self.freshNonce()], key: key)
        server.remoteRuntime.actionPerformer = { _, _ in ["ok": true] }
        let answer = await server.routeRemoteRequest(method: "POST", body: body)
        #expect(answer.hasPrefix("HTTP/1.1 200"))
    }

    // MARK: - R2: failed/cancelled listener

    @Test("R2: занятый порт — листнер сбрасывается, следующий старт работает")
    func failedListenerCanBeRestarted() async throws {
        // Исключение п. 6.6 (тест занятости): единственное место, где сервер
        // стартует на ненулевом порту. Номер не фиксированный — его выдала ОС
        // сокету-блокировщику, прочитан через getsockname; список исключений
        // закрыт в TestPortLiteralGuardTests.
        let blocker = try Self.occupyPort(0)
        let port = try Self.localPort(of: blocker)
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        defer { server.stopRemote() }
        try server.startRemote(port: port, sessionKey: RemoteCipher.makeSessionKey())
        try await Self.waitUntil { !server.remoteRuntime.isListening }
        close(blocker)

        try server.startRemote(port: port, sessionKey: RemoteCipher.makeSessionKey())
        #expect(server.remoteRuntime.isListening)
        try await Self.waitUntilListening(port: port)
        let raw = "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n"
        #expect(try await Self.rawExchange(port: port, send: Data(raw.utf8)).hasPrefix("HTTP/1.1 400"))
    }

    @Test("R2: отменённый извне листнер (stop()) не блокирует новый старт")
    func cancelledListenerCanBeRestarted() async throws {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        defer { server.stopRemote() }
        try server.startRemote(port: 0, sessionKey: RemoteCipher.makeSessionKey())
        _ = try await Self.listeningPort(server)
        server.stop()
        try await Self.waitUntil { !server.remoteRuntime.isListening }
        let key = RemoteCipher.makeSessionKey()
        let used = try server.startRemote(port: 0, sessionKey: key)
        #expect(used == key)
        _ = try await Self.listeningPort(server)
    }

    // MARK: - R3: reconnect

    @Test("R3: connect → disconnect → connect, вызов снова проходит")
    func clientReconnectsAfterDisconnect() async throws {
        let (server, key, counter) = Self.makeCountingServer()
        defer { server.stopRemote() }
        let port = try await Self.listeningPort(server)
        let client = RemoteMyCoderClient()
        let keyText = key.base64EncodedString()
        _ = try await client.connect(host: "127.0.0.1", port: port, token: "t", sessionKey: keyText)
        #expect(try await client.call(action: "app.state")["ok"] as? Bool == true)
        client.disconnect()
        _ = try await client.connect(host: "127.0.0.1", port: port, token: "t", sessionKey: keyText)
        #expect(try await client.call(action: "app.state")["ok"] as? Bool == true)
        #expect(counter.value == 2)
    }

    @Test("R3/C2: клиент показывает текст отказа сервера, а не только HTTP-код")
    func clientSurfacesServerError() async throws {
        let (server, key, _) = Self.makeCountingServer()
        defer { server.stopRemote() }
        let port = try await Self.listeningPort(server)
        server.remoteRuntime.clock = { Date().addingTimeInterval(3_600) }
        let client = RemoteMyCoderClient()
        _ = try await client.connect(host: "127.0.0.1", port: port, token: "t",
                                     sessionKey: key.base64EncodedString())
        do {
            _ = try await client.call(action: "app.state")
            Issue.record("skewed call must fail")
        } catch {
            #expect(error.localizedDescription.contains("clock skew"))
        }
    }

    // MARK: - R4: concurrent access

    @Test("R4: параллельные connect/disconnect/чтения клиента и дисплея не ломаются")
    func concurrentClientAndDisplayAccess() async throws {
        let client = RemoteMyCoderClient()
        let key = RemoteCipher.makeSessionKey().base64EncodedString()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask {
                    if index % 2 == 0 {
                        // `connect` сети не трогает; порт штатный, номер не нужен.
                        _ = try? await client.connect(host: "10.0.0.\(index % 250)",
                                                      token: "t", sessionKey: key)
                        RemoteActionDisplay.state = ["i": index]
                        RemoteActionDisplay.screenshot = Data([UInt8(index % 256)])
                    } else {
                        client.disconnect()
                        _ = client.connection?.host
                        _ = RemoteActionDisplay.state
                        _ = RemoteActionDisplay.screenshot
                    }
                }
            }
        }
        RemoteActionDisplay.state = nil
        RemoteActionDisplay.screenshot = nil
    }

    // MARK: - R5: read timeout only for the reading phase

    @Test("R5: клиент, не дописавший заголовки, отключается по таймауту чтения")
    func stalledRequestIsClosed() async throws {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        server.remoteRuntime.readTimeout = 0.5
        try server.startRemote(port: 0, sessionKey: RemoteCipher.makeSessionKey())
        defer { server.stopRemote() }
        let port = try await Self.listeningPort(server)
        let started = Date()
        let answer = try await Self.rawExchange(port: port, send: Data("POST / HTTP/1.1\r\nContent-Le".utf8))
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(answer.hasPrefix("HTTP/1.1 408") || answer.isEmpty)
    }

    @Test("R5: долгое действие после чтения запроса не обрезается таймаутом")
    func longActionIsNotCut() async throws {
        let (server, key, counter) = Self.makeCountingServer(delay: 1.5)
        server.remoteRuntime.readTimeout = 0.5
        defer { server.stopRemote() }
        let port = try await Self.listeningPort(server)
        let client = RemoteMyCoderClient()
        _ = try await client.connect(host: "127.0.0.1", port: port, token: "t",
                                     sessionKey: key.base64EncodedString())
        #expect(try await client.call(action: "ceo.acceptSpec")["ok"] as? Bool == true)
        #expect(counter.value == 1)
    }

    // MARK: - Helpers

    final class Counter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func increment() { count.withLock { $0 += 1 } }
    }

    static func makeCountingServer(delay: TimeInterval = 0)
        -> (MyCoderAPIServer, Data, Counter) {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        let counter = Counter()
        server.remoteRuntime.actionPerformer = { action, _ in
            if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            counter.increment()
            return ["ok": true, "action": action]
        }
        let key = RemoteCipher.makeSessionKey()
        _ = try? server.startRemote(port: 0, sessionKey: key)
        return (server, key, counter)
    }

    static func seal(_ object: [String: Any], key: Data) throws -> String {
        try RemoteCipher.seal(JSONSerialization.data(withJSONObject: object), key: key)
    }

    static func freshNonce() -> String {
        Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    }

    static func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("condition not met within \(timeout) s")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Фактический порт удалённого листнера, уже принимающего соединения.
    ///
    /// - Input: сервер после `startRemote(port: 0, …)`.
    /// - Output: порт, выданный ОС.
    /// - What: ждёт, пока листнер сообщит порт (не дольше 5 с — иначе ошибка), затем реального accept на нём.
    /// - Dependencies: `RemoteServerRuntime.boundPort`, `waitUntilListening`.
    static func listeningPort(_ server: MyCoderAPIServer) async throws -> UInt16 {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let port = server.remoteRuntime.boundPort, port > 0 {
                try await waitUntilListening(port: port)
                return port
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw RemoteClientError.badResponse("remote listener did not report its port within 5 s")
    }

    /// Номер порта, который ОС выдала сокету при bind на 0.
    ///
    /// - Input: дескриптор привязанного сокета.
    /// - Output: локальный порт.
    /// - What: `getsockname`; сбой — ошибка.
    /// - Dependencies: BSD sockets.
    static func localPort(of fd: Int32) throws -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0 else { throw RemoteClientError.badResponse("getsockname failed") }
        return UInt16(bigEndian: address.sin_port)
    }

    /// Ждёт, пока на порту реально принимаются TCP-соединения.
    static func waitUntilListening(port: UInt16) async throws {
        try await waitUntil {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var address = loopback(port)
            return withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
        }
    }

    static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    /// Занимает порт обычным BSD-сокетом без SO_REUSEPORT.
    static func occupyPort(_ port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 1) == 0 else {
            close(fd)
            throw RemoteClientError.badResponse("cannot occupy port \(port)")
        }
        return fd
    }

    /// Шлёт сырые байты и читает ответ до закрытия соединения сервером.
    static func rawExchange(port: UInt16, send payload: Data) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                defer { close(fd) }
                var timeout = timeval(tv_sec: 10, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                var address = loopback(port)
                let connected = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                guard connected == 0 else {
                    continuation.resume(throwing: RemoteClientError.badResponse("connect failed"))
                    return
                }
                _ = payload.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                var received = Data()
                var chunk = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = read(fd, &chunk, chunk.count)
                    if count <= 0 { break }
                    received.append(contentsOf: chunk[0..<count])
                }
                continuation.resume(returning: String(decoding: received, as: UTF8.self))
            }
        }
    }
}

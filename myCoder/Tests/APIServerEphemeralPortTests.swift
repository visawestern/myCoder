import Foundation
import Testing
import MyCoderTestSupport
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore

/// Два экземпляра сервера (разные процессы параллельного прогона или два
/// myCoder) не должны делить один порт: при фиксированном номере и
/// `allowLocalEndpointReuse` оба слушали один порт, и запрос уходил в чужой
/// экземпляр (401/пустой ответ → тест ждал до таймаута). Порт 0 даёт каждому
/// свой порт от ОС, а сервер сообщает фактический номер.
@Suite("API-сервер на порту 0: экземпляры не делят порт")
struct APIServerEphemeralPortTests {

    /// Ждёт, пока сервер сообщит фактический порт.
    ///
    /// - Input: `read` — чтение порта (nil, пока слушатель не готов); `timeout` в секундах.
    /// - Output: фактический порт.
    /// - What: опрашивает каждые 20 мс по монотонным часам; при последнем пробуждении ещё раз читает порт.
    /// - Dependencies: `ListenerFixtureWait`.
    static func waitBound(timeout: TimeInterval = 5, _ read: () -> UInt16?) async throws -> UInt16 {
        let port = try await ListenerFixtureWait.first(ContinuousClock(), timeout: .seconds(timeout)) {
            read().flatMap { $0 > 0 ? $0 : nil }
        }
        guard let port else {
            throw RemoteClientError.badResponse("listener did not report its port within \(timeout) s")
        }
        return port
    }

    /// HTTP-статус GET /api/actions с заданным токеном.
    ///
    /// - Input: порт и токен.
    /// - Output: код ответа.
    /// - What: настоящий HTTP-запрос с таймаутом 10 с (не бесконечное ожидание).
    /// - Dependencies: `URLSession`.
    static func status(port: UInt16, token: String) async throws -> Int {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/actions")!)
        request.timeoutInterval = 10
        request.setValue(token, forHTTPHeaderField: "X-MyCoder-Token")
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? -1
    }

    @Test("два сервера на порту 0 получают разные реальные порты, каждый принимает только свой токен")
    func twoInstancesGetDistinctPorts() async throws {
        let first = MyCoderAPIServer()
        first.apiToken = "token-first-\(UUID().uuidString)"
        let second = MyCoderAPIServer()
        second.apiToken = "token-second-\(UUID().uuidString)"
        defer { first.stop(); second.stop() }
        first.start(port: 0)
        second.start(port: 0)

        let firstPort = try await Self.waitBound { first.boundPort() }
        let secondPort = try await Self.waitBound { second.boundPort() }
        #expect(firstPort != secondPort)
        #expect(try await Self.status(port: firstPort, token: first.apiToken ?? "") == 200)
        // Чужой токен на втором экземпляре — 401: запрос попал именно в него.
        #expect(try await Self.status(port: secondPort, token: first.apiToken ?? "") == 401)
    }

    @Test("удалённый слушатель на порту 0 сообщает выданный ОС порт, а после остановки — nil")
    func remoteListenerReportsBoundPort() async throws {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        try server.startRemote(port: 0, sessionKey: RemoteCipher.makeSessionKey())
        let port = try await Self.waitBound { server.remoteRuntime.boundPort }
        #expect(port > 0)
        server.stopRemote()
        #expect(server.remoteRuntime.boundPort == nil)
    }

    @Test("REST-слушатель после остановки не сообщает старый порт")
    func restListenerForgetsPortAfterStop() async throws {
        let server = MyCoderAPIServer()
        server.apiToken = "token-\(UUID().uuidString)"
        defer { server.stop() }
        server.start(port: 0)
        let port = try await Self.waitBound { server.boundPort() }
        server.stop()
        // Номер уже может достаться другому процессу — сервер его не помнит.
        #expect(server.boundPort() == nil)
        try await Self.waitUntilRefused(port: port)
    }

    @Test("MYCODER_API_PORT заменяет только штатный порт, порт 0 тестов остаётся за ОС")
    func configuredPortKeepsExplicitPorts() {
        let standard = MyCoderAPIServer.fixedPort
        let custom = standard &+ 1
        let override = ["MYCODER_API_PORT": String(custom)]
        #expect(MyCoderAPIServer.configuredPort(environment: [:]) == standard)
        #expect(MyCoderAPIServer.configuredPort(environment: override) == custom)
        // Экспортированная переменная не сводит параллельные тесты на один номер.
        #expect(MyCoderAPIServer.configuredPort(requested: 0, environment: override) == 0)
        for broken in ["0", "abc", "", String(Int(UInt16.max) + 1)] {
            #expect(MyCoderAPIServer.configuredPort(environment: ["MYCODER_API_PORT": broken]) == standard,
                    "значение \(broken) должно игнорироваться")
        }
    }

    @Test("два API и два удалённых сервера параллельно: свои порты, свои подключения, после остановки порты свободны")
    func twoAPIAndTwoRemoteServersRunSideBySide() async throws {
        let first = try Self.makeInstance("a")
        let second = try Self.makeInstance("b")
        defer {
            for instance in [first, second] {
                instance.server.stopRemote()
                instance.server.stop()
            }
        }
        let apiA = try await Self.waitBound { first.server.boundPort() }
        let apiB = try await Self.waitBound { second.server.boundPort() }
        let remoteA = try await RemoteHardeningTests.listeningPort(first.server)
        let remoteB = try await RemoteHardeningTests.listeningPort(second.server)
        #expect(Set([apiA, apiB, remoteA, remoteB]).count == 4,
                "ОС выдала каждому слушателю свой порт: \([apiA, apiB, remoteA, remoteB])")

        // Только Sendable-значения уходят в параллельные запросы.
        let (tokenA, tokenB) = (first.apiToken, second.apiToken)
        let (keyA, keyB) = (first.remoteKey, second.remoteKey)
        async let ownA = Self.status(port: apiA, token: tokenA)
        async let ownB = Self.status(port: apiB, token: tokenB)
        async let foreignOnB = Self.status(port: apiB, token: tokenA)
        async let remoteOnA = Self.remoteInstance(port: remoteA, token: "remote-a", key: keyA)
        async let remoteOnB = Self.remoteInstance(port: remoteB, token: "remote-b", key: keyB)
        #expect(try await ownA == 200)
        #expect(try await ownB == 200)
        // Чужой токен — 401: запрос попал именно во второй экземпляр.
        #expect(try await foreignOnB == 401)
        #expect(try await remoteOnA == "a")
        #expect(try await remoteOnB == "b")
        // Ключ первого экземпляра второй удалённый сервер не открывает.
        await #expect(throws: (any Error).self) {
            _ = try await Self.remoteInstance(port: remoteB, token: "remote-a", key: keyA)
        }

        first.server.stopRemote()
        first.server.stop()
        #expect(first.server.boundPort() == nil)
        #expect(first.server.remoteRuntime.boundPort == nil)
        try await Self.waitUntilRefused(port: apiA)
        try await Self.waitUntilRefused(port: remoteA)
        // Остановка первого не задела второй.
        #expect(try await Self.status(port: apiB, token: tokenB) == 200)
        #expect(try await Self.remoteInstance(port: remoteB, token: "remote-b", key: keyB) == "b")

        second.server.stopRemote()
        second.server.stop()
        try await Self.waitUntilRefused(port: apiB)
        try await Self.waitUntilRefused(port: remoteB)
    }

    // MARK: - Помощники параллельного прогона

    /// Один экземпляр myCoder в тесте: свой API-токен и свой ключ удалённого канала.
    struct Instance {
        let server: MyCoderAPIServer
        let apiToken: String
        let remoteKey: Data
    }

    /// Поднимает REST и удалённый слушатель одного экземпляра на портах от ОС.
    ///
    /// - Input: метка экземпляра (попадает в токены и в ответ удалённого действия).
    /// - Output: экземпляр с запущенными слушателями.
    /// - What: `start(port: 0)` и `startRemote(port: 0, …)`; удалённое действие отвечает своей меткой, чтобы было видно, какой сервер ответил.
    /// - Dependencies: `MyCoderAPIServer`, `InMemoryRemoteTokenStore`, `RemoteCipher`.
    static func makeInstance(_ label: String) throws -> Instance {
        let server = MyCoderAPIServer()
        let apiToken = "token-\(label)-\(UUID().uuidString)"
        server.apiToken = apiToken
        server.remoteTokenStore = InMemoryRemoteTokenStore("remote-\(label)")
        server.remoteRuntime.actionPerformer = { action, _ in
            ["ok": true, "instance": label, "action": action]
        }
        let key = RemoteCipher.makeSessionKey()
        server.start(port: 0)
        try server.startRemote(port: 0, sessionKey: key)
        return Instance(server: server, apiToken: apiToken, remoteKey: key)
    }

    /// Метка экземпляра, ответившего на запечатанный удалённый вызов.
    ///
    /// - Input: порт удалённого слушателя, токен и ключ сессии.
    /// - Output: значение `instance` из ответа сервера.
    /// - What: отдельный клиент на каждый вызов; ошибка канала (чужой ключ, отказ сервера) пробрасывается.
    /// - Dependencies: `RemoteMyCoderClient`.
    static func remoteInstance(port: UInt16, token: String, key: Data) async throws -> String {
        let client = RemoteMyCoderClient()
        defer { client.disconnect() }
        _ = try await client.connect(host: "127.0.0.1", port: port, token: token,
                                     sessionKey: key.base64EncodedString())
        let answer = try await client.call(action: "app.state")
        return answer["instance"] as? String ?? ""
    }

    /// Ждёт, пока на порту перестанут принимать соединения.
    ///
    /// - Input: порт остановленного слушателя; `timeout` в секундах.
    /// - Output: нет; по истечении — ошибка, а не вечное ожидание.
    /// - What: опрашивает каждые 20 мс; отказ в соединении (`ECONNREFUSED`) значит, что слушатель закрыт и порт освобождён. Порт выдан ОС из большого диапазона, поэтому чужой процесс за эти секунды его почти наверняка не займёт.
    /// - Dependencies: `connectionRefused(port:)`, `ListenerFixtureWait`.
    static func waitUntilRefused(port: UInt16, timeout: TimeInterval = 5) async throws {
        let refused = try await ListenerFixtureWait.first(ContinuousClock(), timeout: .seconds(timeout)) {
            connectionRefused(port: port) ? true : nil
        }
        guard refused == true else {
            throw RemoteClientError.badResponse("port \(port) still accepts connections \(timeout) s after stop")
        }
    }

    /// Отказывает ли loopback-порт в TCP-соединении прямо сейчас.
    ///
    /// - Input: порт.
    /// - Output: true — `connect` вернул `ECONNREFUSED`; false — соединение принято или иная ошибка.
    /// - What: блокирующий `connect` к 127.0.0.1; на loopback отказ приходит сразу.
    /// - Dependencies: BSD sockets, `RemoteHardeningTests.loopback`.
    static func connectionRefused(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = RemoteHardeningTests.loopback(port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result != 0 && errno == ECONNREFUSED
    }
}

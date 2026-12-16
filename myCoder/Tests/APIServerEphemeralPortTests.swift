import Foundation
import Testing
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
    /// - What: опрашивает каждые 20 мс; по истечении бросает ошибку, а не ждёт вечно.
    /// - Dependencies: `Task.sleep`.
    static func waitBound(timeout: TimeInterval = 5, _ read: () -> UInt16?) async throws -> UInt16 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let port = read(), port > 0 { return port }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw RemoteClientError.badResponse("listener did not report its port within \(timeout) s")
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
}

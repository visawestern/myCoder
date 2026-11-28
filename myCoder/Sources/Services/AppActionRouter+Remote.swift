import Foundation

/// Шов для действий удалённого пульта: прод использует реальный клиент,
/// тесты подменяют контроллер без сети.
protocol RemoteControlling: AnyObject {
    var isConnected: Bool { get }
    func connect(host: String, port: UInt16, token: String, sessionKey: String) async throws -> [String: Any]
    func call(action: String, params: [String: Any]) async throws -> [String: Any]
    func state() async throws -> [String: Any]
    func screenshot() async throws -> Data
    func disconnect()
}

extension RemoteMyCoderClient: RemoteControlling {
    var isConnected: Bool { connection != nil }
}

enum RemoteActionRuntime {
    static var controller: any RemoteControlling = RemoteMyCoderClient.shared
}

extension AppActionRouter {
    /// Готовит слушатель запечатанных вызовов (HTTP + AES-128-GCM) и отдаёт
    /// токен + ключ для передачи вне сети.
    ///
    /// Если листнер уже работает, возвращается действующий ключ (новый
    /// не генерируется в обход сервера), поэтому повторный старт никогда не
    /// выдаёт ключ, который сервер отвергнет.
    func startRemoteServer(server: MyCoderAPIServer = .shared,
                           port: UInt16 = RemoteMyCoderSession.tlsPort,
                           tokenStore: RemoteTokenStoring = UserDefaultsRemoteTokenStore()) throws -> [String: Any] {
        let token = RemoteMyCoderSession.token(store: tokenStore)
        let key = try server.startRemote(port: port, sessionKey: RemoteCipher.makeSessionKey())
        return ["ok": true, "port": port,
                "token": token, "sessionKey": key.base64EncodedString()]
    }

    func stopRemoteServer() -> [String: Any] {
        MyCoderAPIServer.shared.stopRemote()
        return ["ok": true]
    }

    /// Подключается к другому myCoder (HTTP + GCM-конверт) и сохраняет сессионный ключ.
    func remoteConnect(params: [String: Any]) async throws -> [String: Any] {
        let host = try requireString("host", params)
        let port = int(params["port"]).flatMap { UInt16(exactly: $0) } ?? RemoteMyCoderSession.tlsPort
        let token = try requireString("token", params)
        let sessionKey = try requireString("sessionKey", params)
        return try await RemoteActionRuntime.controller.connect(
            host: host, port: port, token: token, sessionKey: sessionKey)
    }

    /// Возвращает живой JSON-снапшот удалённого `AppState`.
    func remoteState(refresh: Bool) async throws -> [String: Any] {
        if refresh {
            let snapshot = try await RemoteActionRuntime.controller.state()
            RemoteActionDisplay.state = snapshot
        }
        return RemoteActionDisplay.state ?? [:]
    }

    func remoteInvoke(params: [String: Any]) async throws -> [String: Any] {
        let action = try requireString("action", params)
        let nested = params["params"] as? [String: Any] ?? [:]
        let result = try await RemoteActionRuntime.controller.call(action: action, params: nested)
        RemoteActionDisplay.state = try? await RemoteActionRuntime.controller.state()
        return result
    }

    func remoteScreenshot() async throws -> [String: Any] {
        let png = try await RemoteActionRuntime.controller.screenshot()
        RemoteActionDisplay.screenshot = png
        return ["ok": true, "bytes": png.count]
    }

    func remoteDisconnect() -> [String: Any] {
        RemoteActionRuntime.controller.disconnect()
        RemoteActionDisplay.state = nil
        RemoteActionDisplay.screenshot = nil
        return ["ok": true]
    }
}

/// Последний полученный снимок удалённого окна (только в памяти).
/// Пишется из действий роутера, читается панелью — доступ под блокировкой.
enum RemoteActionDisplay {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stateStorage: [String: Any]?
    nonisolated(unsafe) private static var screenshotStorage: Data?

    static var state: [String: Any]? {
        get { lock.lock(); defer { lock.unlock() }; return stateStorage }
        set { lock.lock(); stateStorage = newValue; lock.unlock() }
    }

    static var screenshot: Data? {
        get { lock.lock(); defer { lock.unlock() }; return screenshotStorage }
        set { lock.lock(); screenshotStorage = newValue; lock.unlock() }
    }
}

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
    /// Готовит защищённый слушатель и отдаёт токен + ключ вне сети.
    func startRemoteServer() throws -> [String: Any] {
        let token = RemoteMyCoderSession.token()
        let key = RemoteCipher.makeSessionKey()
        try MyCoderAPIServer.shared.startRemote(sessionKey: key)
        return ["ok": true, "port": RemoteMyCoderSession.tlsPort,
                "token": token, "sessionKey": key.base64EncodedString()]
    }

    func stopRemoteServer() -> [String: Any] {
        MyCoderAPIServer.shared.stopRemote()
        return ["ok": true]
    }

    /// Подключается к другому myCoder по HTTPS и сохраняет сессионный ключ.
    func remoteConnect(params: [String: Any]) async throws -> [String: Any] {
        let host = try requireString("host", params)
        let port = UInt16(int(params["port"]) ?? Int(RemoteMyCoderSession.tlsPort)) ?? RemoteMyCoderSession.tlsPort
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
enum RemoteActionDisplay {
    static var state: [String: Any]?
    static var screenshot: Data?
}

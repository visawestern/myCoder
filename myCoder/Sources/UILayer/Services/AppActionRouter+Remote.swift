import Foundation

/// Шов для действий удалённого пульта: прод использует реальный клиент,
/// тесты подменяют контроллер без сети.
package protocol RemoteControlling: AnyObject {
    var isConnected: Bool { get }
    /// Требование шва: сохранить токен и ключ удалённого myCoder.
    ///
    /// - Input: хост, порт, токен и base64 16-байтного ключа сессии.
    /// - Output: JSON-ответ о подключении.
    /// - What: реализация (`RemoteMyCoderClient`) только запоминает параметры, сетевого handshake нет; тесты подменяют контроллер.
    /// - Dependencies: нет.
    func connect(host: String, port: UInt16, token: String, sessionKey: String) async throws -> [String: Any]
    /// Требование шва: выполнить действие на удалённом myCoder.
    ///
    /// - Input: имя действия и его параметры.
    /// - Output: JSON-ответ удалённой стороны.
    /// - What: реальный клиент запечатывает вызов в AES-128-GCM конверт и бросает ошибку при `ok:false`.
    /// - Dependencies: нет.
    func call(action: String, params: [String: Any]) async throws -> [String: Any]
    /// Требование шва: получить снапшот состояния удалённого myCoder.
    ///
    /// - Input: нет.
    /// - Output: JSON `app.state` удалённой стороны.
    /// - What: эквивалентно `call(action: "app.state")`.
    /// - Dependencies: нет.
    func state() async throws -> [String: Any]
    /// Требование шва: получить PNG окна удалённого myCoder.
    ///
    /// - Input: нет.
    /// - Output: байты PNG.
    /// - What: бросает ошибку, если PNG в ответе отсутствует или пуст.
    /// - Dependencies: нет.
    func screenshot() async throws -> Data
    /// Требование шва: разорвать соединение с удалённым myCoder.
    ///
    /// - Input: нет.
    /// - Output: нет (эффект: соединение забыто, запросы отменены).
    /// - What: сброс токена и ключа в памяти клиента.
    /// - Dependencies: нет.
    func disconnect()
}

extension RemoteMyCoderClient: RemoteControlling {
    package var isConnected: Bool { connection != nil }
}

package enum RemoteActionRuntime {
    package static var controller: any RemoteControlling = RemoteMyCoderClient.shared
}

extension AppActionRouter {
    /// Готовит слушатель запечатанных вызовов (HTTP + AES-128-GCM) и отдаёт
    /// токен + ключ для передачи вне сети.
    ///
    /// Если листнер уже работает, возвращается действующий ключ (новый
    /// не генерируется в обход сервера), поэтому повторный старт никогда не
    /// выдаёт ключ, который сервер отвергнет.
    /// - Input: `server` — MyCoderAPIServer, `port` — UInt16, `tokenStore` — RemoteTokenStoring
    /// - Output: [String: Any]
    /// - What: Готовит слушатель запечатанных вызовов (HTTP + AES-128-GCM) и отдаёт токен + ключ для передачи вне сети.
    /// - Dependencies: `MyCoderAPIServer`, `UInt16`, `RemoteMyCoderSession.tlsPort`, `RemoteTokenStoring`, `UserDefaultsRemoteTokenStore`, `RemoteMyCoderSession.token`
    package func startRemoteServer(server: MyCoderAPIServer = .shared,
                           port: UInt16 = RemoteMyCoderSession.tlsPort,
                           tokenStore: RemoteTokenStoring = UserDefaultsRemoteTokenStore()) throws -> [String: Any] {
        let token = RemoteMyCoderSession.token(store: tokenStore)
        let key = try server.startRemote(port: port, sessionKey: RemoteCipher.makeSessionKey())
        return ["ok": true, "port": port,
                "token": token, "sessionKey": key.base64EncodedString()]
    }

    /// Останавливает удалённый листнер этого экземпляра myCoder.
    ///
    /// - Input: нет.
    /// - Output: `["ok": true]`.
    /// - What: делегирует `MyCoderAPIServer.shared.stopRemote()`; идемпотентно, ошибок не бросает.
    /// - Dependencies: `MyCoderAPIServer`.
    package func stopRemoteServer() -> [String: Any] {
        MyCoderAPIServer.shared.stopRemote()
        return ["ok": true]
    }

    /// Подключается к другому myCoder (HTTP + GCM-конверт) и сохраняет сессионный ключ.
    /// - Input: `params` — [String: Any]
    /// - Output: [String: Any]
    /// - What: Подключается к другому myCoder (HTTP + GCM-конверт) и сохраняет сессионный ключ.
    /// - Dependencies: `UInt16`, `RemoteMyCoderSession.tlsPort`, `RemoteActionRuntime.controller`
    package func remoteConnect(params: [String: Any]) async throws -> [String: Any] {
        let host = try requireString("host", params)
        let port = int(params["port"]).flatMap { UInt16(exactly: $0) } ?? RemoteMyCoderSession.tlsPort
        let token = try requireString("token", params)
        let sessionKey = try requireString("sessionKey", params)
        return try await RemoteActionRuntime.controller.connect(
            host: host, port: port, token: token, sessionKey: sessionKey)
    }

    /// Возвращает живой JSON-снапшот удалённого `AppState`.
    /// - Input: `refresh` — Bool
    /// - Output: [String: Any]
    /// - What: Возвращает живой JSON-снапшот удалённого `AppState`.
    /// - Dependencies: `RemoteActionRuntime.controller`, `RemoteActionDisplay.state`
    package func remoteState(refresh: Bool) async throws -> [String: Any] {
        if refresh {
            let snapshot = try await RemoteActionRuntime.controller.state()
            RemoteActionDisplay.state = snapshot
        }
        return RemoteActionDisplay.state ?? [:]
    }

    /// Выполняет произвольное действие на удалённом myCoder и обновляет отображаемое состояние.
    ///
    /// - Input: `params["action"]` (обязательно) и вложенный словарь `params["params"]`.
    /// - Output: ответ удалённой стороны.
    /// - What: без `action` бросает ошибку валидации; после вызова пробует обновить `RemoteActionDisplay.state` (ошибка снапшота подавляется через `try?`, результат действия не теряется).
    /// - Dependencies: `RemoteActionRuntime.controller`, `RemoteActionDisplay`.
    package func remoteInvoke(params: [String: Any]) async throws -> [String: Any] {
        let action = try requireString("action", params)
        let nested = params["params"] as? [String: Any] ?? [:]
        let result = try await RemoteActionRuntime.controller.call(action: action, params: nested)
        RemoteActionDisplay.state = try? await RemoteActionRuntime.controller.state()
        return result
    }

    /// Запрашивает PNG удалённого окна и кладёт его в панель.
    ///
    /// - Input: нет.
    /// - Output: `["ok": true, "bytes": N]` без самих байтов.
    /// - What: сохраняет PNG в `RemoteActionDisplay.screenshot` (только память); ошибки сети и отсутствие PNG пробрасываются.
    /// - Dependencies: `RemoteActionRuntime.controller`, `RemoteActionDisplay`.
    package func remoteScreenshot() async throws -> [String: Any] {
        let png = try await RemoteActionRuntime.controller.screenshot()
        RemoteActionDisplay.screenshot = png
        return ["ok": true, "bytes": png.count]
    }

    /// Отключается от удалённого myCoder и очищает показанные данные.
    ///
    /// - Input: нет.
    /// - Output: `["ok": true]`.
    /// - What: вызывает `disconnect()` контроллера и обнуляет сохранённые снапшот состояния и скриншот, чтобы панель не показывала устаревшее.
    /// - Dependencies: `RemoteActionRuntime.controller`, `RemoteActionDisplay`.
    package func remoteDisconnect() -> [String: Any] {
        RemoteActionRuntime.controller.disconnect()
        RemoteActionDisplay.state = nil
        RemoteActionDisplay.screenshot = nil
        return ["ok": true]
    }

    /// Диспетчер remote-действий главного `perform` (вынесен из основного
    /// файла роутера ради лимита 600 строк — поведение не меняется).
    ///
    /// - Input: `action` — имя remote-действия; `params` — его параметры.
    /// - Output: ответ соответствующего remote-обработчика.
    /// - What: маршрутизирует семь `remote.*` действий на существующие
    ///   обработчики этого файла; незнакомое действие — failed.
    /// - Dependencies: обработчики `remote*` этого расширения.
    package func remoteAction(action: String, params: [String: Any]) async throws -> [String: Any] {
        switch action {
        case "remote.server.start": return try startRemoteServer()
        case "remote.server.stop": return stopRemoteServer()
        case "remote.token": return ["token": RemoteMyCoderSession.token()]
        case "remote.connect": return try await remoteConnect(params: params)
        case "remote.state": return try await remoteState(refresh: bool(params["refresh"]) ?? true)
        case "remote.invoke": return try await remoteInvoke(params: params)
        case "remote.screenshot": return try await remoteScreenshot()
        case "remote.disconnect": return remoteDisconnect()
        default: throw AppActionError.failed("unhandled remote action \(action)")
        }
    }
}

/// Последний полученный снимок удалённого окна (только в памяти).
/// Пишется из действий роутера, читается панелью — доступ под блокировкой.
package enum RemoteActionDisplay {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stateStorage: [String: Any]?
    nonisolated(unsafe) private static var screenshotStorage: Data?

    package static var state: [String: Any]? {
        get { lock.lock(); defer { lock.unlock() }; return stateStorage }
        set { lock.lock(); stateStorage = newValue; lock.unlock() }
    }

    package static var screenshot: Data? {
        get { lock.lock(); defer { lock.unlock() }; return screenshotStorage }
        set { lock.lock(); screenshotStorage = newValue; lock.unlock() }
    }
}

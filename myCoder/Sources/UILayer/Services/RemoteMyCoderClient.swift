import Foundation

package enum RemoteClientError: LocalizedError {
    case notConnected
    case badResponse(String)
    case rejected(String)

    package var errorDescription: String? {
        switch self {
        case .notConnected: return "No active remote myCoder connection"
        case .badResponse(let detail): return "Bad remote response: \(detail)"
        case .rejected(let detail): return "Remote rejected the call: \(detail)"
        }
    }
}

/// Пульт управления вторым экземпляром myCoder без системного хранилища ключей и без TLS-сертификата.
///
/// Сессионный ключ AES-128 и токен передаются между приложениями вне сети
/// (пользователь копирует их из локального REST в панель другого окна). По сети
/// никогда не уходит открытый токен: каждое тело — сжатый запечатанный конверт
/// по обычному HTTP. Внутри конверта — `ts` и одноразовый `nonce`, поэтому
/// перехваченный конверт нельзя проиграть повторно.
///
/// Изменяемое состояние (`connection`, `URLSession`) защищено блокировкой:
/// панель, REST и тесты зовут клиента с разных потоков.
package final class RemoteMyCoderClient: @unchecked Sendable {
    package struct Connection {
        package let host: String
        package let port: UInt16
        package let token: String
        package let key: Data

        package init(host: String, port: UInt16, token: String, key: Data) {
            self.host = host
            self.port = port
            self.token = token
            self.key = key
        }
    }

    package static let shared = RemoteMyCoderClient()

    private let lock = NSLock()
    private var connectionStorage: Connection?
    private var sessionStorage: URLSession?
    private let makeSession: () -> URLSession
    /// Часы для `ts` внутри конверта (тесты подменяют).
    private let clock: () -> Date

    package init(sessionFactory: @escaping () -> URLSession = {
        URLSession(configuration: .ephemeral)
    }, clock: @escaping () -> Date = Date.init) {
        makeSession = sessionFactory
        self.clock = clock
    }

    /// Выполняет замыкание под `NSLock`.
    ///
    /// - Input: замыкание без обращения к другим `locked`-методам.
    /// - Output: результат замыкания.
    /// - What: защищает `connectionStorage` и `sessionStorage`, к которым ходят панель, REST и тесты из разных потоков; блокировка не рекурсивная.
    /// - Dependencies: `NSLock`.
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    package var connection: Connection? { locked { connectionStorage } }

    /// Текущая сессия; после `disconnect()` создаётся заново.
    private var urlSession: URLSession {
        locked {
            if let sessionStorage { return sessionStorage }
            let created = makeSession()
            sessionStorage = created
            return created
        }
    }

    /// Сохраняет out-of-band полученные токен и ключ; сетевого handshake нет.
    ///
    /// - Input: хост, порт, токен и 16-байтный ключ сессии.
    /// - Output: JSON с подтверждением.
    /// - What: проверяет длину ключа и создаёт соединение.
    /// - Dependencies: Foundation.
    package func connect(host: String,
                 port: UInt16 = RemoteMyCoderSession.tlsPort,
                 token: String,
                 sessionKey: String) async throws -> [String: Any] {
        guard let key = Data(base64Encoded: sessionKey), key.count == 16 else {
            throw RemoteClientError.badResponse("session key must be 16 bytes base64")
        }
        locked { connectionStorage = Connection(host: host, port: port, token: token, key: key) }
        return ["ok": true, "transport": "aes-128-gcm", "host": host, "port": port]
    }

    /// Выполняет действие на удалённом myCoder в запечатанном конверте.
    /// - Input: `action` — String, `params` — [String: Any]
    /// - Output: [String: Any]
    /// - What: Выполняет действие на удалённом myCoder в запечатанном конверте.
    /// - Dependencies: `RemoteClientError.notConnected`, `JSONSerialization.data`, `RemoteCipher.seal`, `RemoteClientError.badResponse`, `UTF8`, `RemoteCipher.open`
    package func call(action: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        guard let connection else { throw RemoteClientError.notConnected }
        let payload = try JSONSerialization.data(withJSONObject: [
            "token": connection.token,
            "action": action,
            "params": params,
            "ts": Int(clock().timeIntervalSince1970),
            "nonce": Self.makeNonce()
        ])
        let envelope = try RemoteCipher.seal(payload, key: connection.key)
        let request = try Self.makeRequest(
            host: connection.host, port: connection.port,
            path: "/api/remote/call", body: Data(envelope.utf8))
        let data = try await send(request)
        guard let text = String(data: data, encoding: .utf8) else {
            throw RemoteClientError.badResponse("non-UTF8 envelope")
        }
        let plain = try RemoteCipher.open(text.trimmingCharacters(in: .whitespacesAndNewlines),
                                          key: connection.key)
        let answer = try Self.jsonObject(plain)
        if answer["ok"] as? Bool == false {
            throw RemoteClientError.rejected(Self.errorText(answer))
        }
        return answer
    }

    /// Запрашивает снапшот `AppState` удалённого myCoder.
    ///
    /// - Input: нет.
    /// - Output: JSON действия `app.state`.
    /// - What: обёртка над `call(action:)`; ошибки (нет соединения, отказ, сеть) пробрасываются.
    /// - Dependencies: `call(action:params:)`.
    package func state() async throws -> [String: Any] { try await call(action: "app.state") }

    /// Запрашивает PNG окна удалённого myCoder.
    ///
    /// - Input: нет.
    /// - Output: непустые байты PNG.
    /// - What: вызывает `ui.screenshot` с `inline: true`, декодирует `base64`; если поля нет, оно не base64 или PNG пуст, бросает `badResponse`.
    /// - Dependencies: `call(action:params:)`.
    package func screenshot() async throws -> Data {
        let answer = try await call(action: "ui.screenshot", params: ["inline": true])
        guard let base64 = answer["base64"] as? String,
              let png = Data(base64Encoded: base64), !png.isEmpty else {
            throw RemoteClientError.badResponse("missing PNG in screenshot result")
        }
        return png
    }

    /// Забывает соединение и отменяет запросы в полёте. Следующий `connect`
    /// получит новую `URLSession` (инвалидированную повторно не используем).
    /// - Input: нет
    /// - Output: нет
    /// - What: Забывает соединение и отменяет запросы в полёте. Следующий `connect` получит новую `URLSession` (инвалидированную повторно не используем).
    /// - Dependencies: `URLSession`
    package func disconnect() {
        let session: URLSession? = locked {
            connectionStorage = nil
            let old = sessionStorage
            sessionStorage = nil
            return old
        }
        session?.invalidateAndCancel()
    }

    // MARK: - Pure helpers

    /// 128-битный одноразовый nonce в base64.
/// - Input: нет
/// - Output: String
/// - What: 128-битный одноразовый nonce в base64.
/// - Dependencies: `UInt8.random`
    package static func makeNonce() -> String {
        Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    }

    /// Собирает POST-запрос к удалённому листнеру по обычному HTTP.
    ///
    /// - Input: хост, порт, путь и тело (запечатанный конверт).
    /// - Output: `URLRequest` с `Content-Type: application/octet-stream`;
    ///   бросает `RemoteClientError.badResponse` при невалидном хосте (F-R6-7:
    ///   раньше force-unwrap ронял приложение на опечатке в поле хоста).
    /// - What: URL строится как `http://host:port/path`; токен в заголовки не
    ///   кладётся — он только внутри конверта.
    /// - Dependencies: Foundation, `RemoteClientError`.
    package static func makeRequest(host: String, port: UInt16, path: String,
                            body: Data) throws -> URLRequest {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty,
              let url = URL(string: "http://\(trimmedHost):\(port)\(path)") else {
            throw RemoteClientError.badResponse("invalid remote host: \(host)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    /// Разбирает JSON-данные в словарь.
    ///
    /// - Input: байты JSON.
    /// - Output: словарь `[String: Any]`.
    /// - What: бросает `badResponse("expected JSON object")`, если JSON невалиден или корень не объект.
    /// - Dependencies: Foundation (`JSONSerialization`), `RemoteClientError`.
    package static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw RemoteClientError.badResponse("expected JSON object")
        }
        return dictionary
    }

    /// Достаёт текст ошибки из ответа удалённой стороны.
    ///
    /// - Input: разобранный JSON ответа.
    /// - Output: значение поля `error` или «unknown error».
    /// - What: никаких секретов не содержит: сервер кладёт туда только человекочитаемую причину.
    /// - Dependencies: нет.
    package static func errorText(_ answer: [String: Any]) -> String {
        (answer["error"] as? String) ?? "unknown error"
    }

    /// Отправляет запрос и возвращает тело успешного HTTP-ответа.
    ///
    /// - Input: `URLRequest`.
    /// - Output: тело ответа (конверт).
    /// - What: не-HTTP ответ даёт `badResponse`; статус вне 2xx разбирает открытый JSON с полем `error` (неверный токен, расхождение часов, повтор nonce) и бросает `rejected("HTTP code: ...")`, иначе `badResponse("HTTP code")`.
    /// - Dependencies: `urlSession` (создаётся лениво, пересоздаётся после `disconnect`).
    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteClientError.badResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            // Отказы сервера (токен, clock skew, replay) приходят открытым
            // JSON без секретов — показываем их текст пользователю.
            if let object = try? Self.jsonObject(data), let detail = object["error"] as? String {
                throw RemoteClientError.rejected("HTTP \(http.statusCode): \(detail)")
            }
            throw RemoteClientError.badResponse("HTTP \(http.statusCode)")
        }
        return data
    }
}

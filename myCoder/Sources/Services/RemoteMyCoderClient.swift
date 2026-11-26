import Foundation

enum RemoteClientError: LocalizedError {
    case notConnected
    case badResponse(String)
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "No active remote myCoder connection"
        case .badResponse(let detail): return "Bad remote response: \(detail)"
        case .rejected(let detail): return "Remote rejected the call: \(detail)"
        }
    }
}

/// Пульт управления вторым экземпляром myCoder.
///
/// Handshake идёт только по HTTPS с pinning сертификата: в нём передаются
/// токен и сгенерированный клиентом 16-байтный ключ сессии. Все последующие
/// вызовы — сжатые и запечатанные AES-128-GCM конверты (`RemoteCipher`).
final class RemoteMyCoderClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    struct Connection {
        let host: String
        let port: UInt16
        let token: String
        let key: Data
        let sessionID: String
    }

    static let shared = RemoteMyCoderClient()

    private(set) var connection: Connection?
    private let makeSession: (URLSessionDelegate) -> URLSession

    /// Продовый конструктор: реальный `URLSession` с pinning-делегатом.
    override convenience init() {
        self.init { delegate in
            URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        }
    }

    /// DI-шов для тестов: подмена транспорта без сети.
    init(sessionFactory: @escaping (URLSessionDelegate) -> URLSession) {
        self.makeSession = sessionFactory
        super.init()
    }

    private lazy var urlSession: URLSession = { makeSession(self) }()

    /// Принимаем только закреплённый сертификат локального myCoder.
    func urlSession(_ session: URLSession,
                                didReceive challenge: URLAuthenticationChallenge,
                                completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let pinned = RemoteTLS.isPinned(trust)
        MyCoderAPIServer.appendLog("Remote client serverTrust pinned=\(pinned)")
        completionHandler(pinned ? .useCredential : .cancelAuthenticationChallenge,
                          pinned ? URLCredential(trust: trust) : nil)
    }

    /// Устанавливает защищённое соединение с другим myCoder.
    ///
    /// - Input: хост, HTTPS-порт и токен удалённого приложения.
    /// - Output: JSON ответа handshake (`ok`, `sessionId`).
    /// - What: генерирует ключ сессии и отправляет его вместе с токеном по HTTPS.
    /// - Dependencies: `URLSession`, `RemoteCipher`, `RemoteTLS`.
    func connect(host: String,
                 port: UInt16 = RemoteMyCoderSession.tlsPort,
                 token: String) async throws -> [String: Any] {
        let key = RemoteCipher.makeSessionKey()
        let body = try JSONSerialization.data(withJSONObject: [
            "token": token,
            "key": key.base64EncodedString(),
            "client": "myCoder"
        ])
        let request = Self.makeRequest(
            host: host, port: port, path: "/api/remote/handshake",
            token: token, body: body, contentType: "application/json")
        let data = try await send(request)
        let answer = try Self.jsonObject(data)
        guard answer["ok"] as? Bool == true else {
            throw RemoteClientError.rejected(Self.errorText(answer))
        }
        let sessionID = answer["sessionId"] as? String ?? ""
        connection = Connection(host: host, port: port, token: token,
                                key: key, sessionID: sessionID)
        return answer
    }

    /// Выполняет действие на удалённом myCoder через запечатанный конверт.
    ///
    /// - Input: имя действия и его параметры.
    /// - Output: JSON результата удалённого `AppActionRouter`.
    /// - What: сжимает JSON, шифрует AES-128-GCM, отправляет по HTTPS.
    /// - Dependencies: активное соединение, `RemoteCipher`.
    func call(action: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        guard let connection else { throw RemoteClientError.notConnected }
        let payload = try JSONSerialization.data(withJSONObject: [
            "action": action, "params": params
        ])
        let envelope = try RemoteCipher.seal(payload, key: connection.key)
        let request = Self.makeRequest(
            host: connection.host, port: connection.port, path: "/api/remote/call",
            token: connection.token, body: Data(envelope.utf8),
            contentType: "text/plain", sessionID: connection.sessionID)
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

    /// Полный JSON-снапшот удалённого `AppState`.
    func state() async throws -> [String: Any] {
        try await call(action: "app.state")
    }

    /// Внутренний скриншот удалённого окна (PNG-байты).
    func screenshot() async throws -> Data {
        let answer = try await call(action: "ui.screenshot", params: ["inline": true])
        guard let base64 = answer["base64"] as? String,
              let png = Data(base64Encoded: base64), !png.isEmpty else {
            throw RemoteClientError.badResponse("missing PNG in screenshot result")
        }
        return png
    }

    /// Разрывает соединение и забывает сессионный ключ.
    func disconnect() {
        connection = nil
        urlSession.invalidateAndCancel()
    }

    // MARK: - Pure helpers (covered by unit tests)

    static func makeRequest(host: String, port: UInt16, path: String,
                            token: String, body: Data,
                            contentType: String, sessionID: String? = nil) -> URLRequest {
        let url = URL(string: "https://\(host):\(port)\(path)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: RemoteMyCoderSession.tokenHeader)
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: RemoteMyCoderSession.sessionHeader)
        }
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw RemoteClientError.badResponse("expected JSON object")
        }
        return dictionary
    }

    static func errorText(_ answer: [String: Any]) -> String {
        (answer["error"] as? String) ?? "unknown error"
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteClientError.badResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RemoteClientError.badResponse("HTTP \(http.statusCode)")
        }
        return data
    }
}

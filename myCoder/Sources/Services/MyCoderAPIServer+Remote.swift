import Foundation
import Network
import Security

/// Защищённый удалённый доступ к этому myCoder.
///
/// HTTPS-листнер (8767) используется только для обмена токеном и сессионным
/// ключом и для запечатанных вызовов. Локальный HTTP (8766) остаётся без
/// токена и не допускает `remote.*` маршруты.
extension MyCoderAPIServer {
    /// Запускает HTTPS-листнер на всех интерфейсах.
    ///
    /// - Input: порт (по умолчанию 8767) и identity из resource bundle.
    /// - Output: none; слушатель живёт до `stop()`/`stopRemote()`.
    /// - What: принимает защищённые handshake и call-запросы.
    /// - Dependencies: Network.framework, RemoteTLS, UserDefaults-токен.
    func startRemote(port: UInt16 = RemoteMyCoderSession.tlsPort) throws {
        guard remoteListener == nil else { return }
        let identity = try RemoteTLS.loadIdentity()
        var privateKey: SecKey?
        let keyStatus = SecIdentityCopyPrivateKey(identity, &privateKey)
        Self.appendLog("Remote TLS identity private key status: \(keyStatus), present: \(privateKey != nil)")
        let params = NWParameters(tls: try RemoteTLS.options(identity: identity),
                                  tcp: NWProtocolTCP.Options())
        // Без `allowLocalEndpointReuse`: общий порт с другим процессом давал
        // IPv6-сокет, на котором TLS-handshake сбрасывался до сертификата.
        // Явно IPv4:
        params.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.any),
            port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { state in
            Self.appendLog("Remote HTTPS listener state: \(state)")
        }
        // Отдельная concurrent-очередь, как в проверенном зонде: общая serial-очередь
        // HTTP-листнера блокировала TLS-handshake до отправки сертификата.
        let remoteQueue = DispatchQueue(label: "mycoder.remote.server", attributes: .concurrent)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: remoteQueue)
            self?.receiveRemoteRequest(connection)
        }
        listener.start(queue: remoteQueue)
        remoteListener = listener
        Self.appendLog("Remote HTTPS listener started on \(port)")
    }

    func stopRemote() {
        remoteListener?.cancel()
        remoteListener = nil
        remoteSessionKeys.removeAll()
    }

    private func receiveRemoteRequest(_ connection: NWConnection, accumulated: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if let error {
                Self.appendLog("Remote HTTPS receive error: \(error)")
            }
            var buffer = accumulated
            if let data, !data.isEmpty { buffer.append(data) }
            guard buffer.count <= 4 * 1024 * 1024 else {
                self.reply(self.remoteError(413, "payload too large"), on: connection)
                return
            }
            guard let separator = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete { connection.cancel() }
                else { self.receiveRemoteRequest(connection, accumulated: buffer) }
                return
            }
            let header = String(decoding: buffer.prefix(upTo: separator.lowerBound), as: UTF8.self)
            let length = Self.contentLength(in: header)
            let bodyStart = separator.upperBound
            guard buffer.count - bodyStart >= length else {
                if isComplete { connection.cancel() }
                else { self.receiveRemoteRequest(connection, accumulated: buffer) }
                return
            }
            let body = String(decoding: buffer[bodyStart..<(bodyStart + length)], as: UTF8.self)
            let parts = (header.components(separatedBy: "\r\n").first ?? "").components(separatedBy: " ")
            let method = parts.first ?? "GET"
            let rawPath = parts.count > 1 ? parts[1] : "/"
            Task { [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                let response = await self.routeRemoteRequest(
                    method: method, path: rawPath, body: body, headers: header)
                self.reply(response, on: connection)
            }
        }
    }

    private func reply(_ response: String, on connection: NWConnection) {
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Маршрутизация HTTPS-запросов. Токен обязателен для каждого вызова.
    ///
    /// - Input: метод, путь, тело и заголовки HTTP.
    /// - Output: готовый HTTP-ответ.
    /// - What: проверяет токен, хранит ключ сессии, выполняет действия и
    ///   возвращает запечатанный результат.
    /// - Dependencies: `RemoteMyCoderSession`, `RemoteCipher`, `AppActionRouter`.
    func routeRemoteRequest(method: String, path: String, body: String,
                            headers: String) async -> String {
        let expected = RemoteMyCoderSession.token(store: remoteTokenStore)
        let presented = Self.header(RemoteMyCoderSession.tokenHeader, in: headers)
        guard RemoteMyCoderSession.isValidToken(presented, expected: expected) else {
            return remoteError(401, "invalid remote token")
        }
        switch (method, path) {
        case ("POST", "/api/remote/handshake"):
            guard let request = try? Self.jsonObject(Data(body.utf8)),
                  let clientToken = request["token"] as? String,
                  RemoteMyCoderSession.isValidToken(clientToken, expected: expected),
                  let keyText = request["key"] as? String,
                  let key = Data(base64Encoded: keyText), key.count == 16 else {
                return remoteError(400, "invalid handshake")
            }
            let sessionID = UUID().uuidString
            remoteSessionKeys[sessionID] = key
            return jsonResponse(["ok": true, "sessionId": sessionID, "remote": "myCoder"])

        case ("POST", "/api/remote/call"):
            let sessionID = Self.header(RemoteMyCoderSession.sessionHeader, in: headers)
            guard let key = remoteSessionKeys[sessionID] else {
                return remoteError(401, "unknown session")
            }
            guard let payload = try? RemoteCipher.open(body.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       key: key),
                  let call = try? Self.jsonObject(payload),
                  let action = call["action"] as? String else {
                return remoteError(400, "invalid sealed call")
            }
            let params = call["params"] as? [String: Any] ?? [:]
            let answer: [String: Any]
            if let appState = await Self.mainRead({ __myCoderAppState }) {
                do {
                    var result = try await AppActionRouter.shared.perform(
                        action: action, params: params, appState: appState)
                    if result["ok"] as? Bool == nil { result["ok"] = true }
                    answer = result
                } catch {
                    answer = ["ok": false, "error": error.localizedDescription]
                }
            } else {
                // Ошибка тоже должна быть запечатана: клиент всегда открывает
                // ответ тем же ключом сессии; иначе клиент не сможет отличить
                // сбой приложения от подмены трафика.
                answer = ["ok": false, "error": "app not ready"]
            }
            guard let sealed = try? JSONSerialization.data(withJSONObject: answer),
                  let envelope = try? RemoteCipher.seal(sealed, key: key) else {
                return remoteError(500, "sealing failed")
            }
            return Self.textResponse(envelope)

        default:
            return remoteError(404, "unknown remote route")
        }
    }

    /// Читает значение заголовка без учёта регистра.
    static func header(_ name: String, in header: String) -> String {
        for line in header.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == name.lowercased() else {
                continue
            }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw RemoteClientError.badResponse("expected JSON object")
        }
        return dictionary
    }

    static func textResponse(_ text: String) -> String {
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(text.utf8.count)\r\n\r\n\(text)"
    }

    func remoteError(_ status: Int, _ message: String) -> String {
        let reason: String
        switch status {
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        default: reason = "Internal Server Error"
        }
        let body = "{\"ok\":false,\"error\":\"\(message)\"}"
        return "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }
}

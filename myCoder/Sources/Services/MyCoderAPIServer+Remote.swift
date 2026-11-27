import Foundation
import Network

/// Удалённый доступ без системного хранилища ключей и без TLS-сертификата: обычный HTTP на 8767,
/// но всё тело — сжатый AES-128-GCM конверт. Токен и сессионный ключ
/// передаются между экземплярами myCoder вне сети (пользователь копирует их
/// из локального REST в панель второго окна).
extension MyCoderAPIServer {
    /// Поднимает слушатель с заранее заданным сессионным ключом.
    ///
    /// - Input: порт и 16-байтный ключ (nil — уже сохранённый).
    /// - Output: none; слушатель живёт до `stop()`/`stopRemote()`.
    /// - What: принимает только запечатанные call-запросы.
    /// - Dependencies: Network.framework, RemoteCipher, UserDefaults-токен.
    func startRemote(port: UInt16 = RemoteMyCoderSession.tlsPort,
                     sessionKey: Data? = nil) throws {
        guard remoteListener == nil else { return }
        if let sessionKey {
            guard sessionKey.count == 16 else {
                throw RemoteClientError.badResponse("session key must be 16 bytes")
            }
            remoteSessionKeys["default"] = sessionKey
        }
        guard remoteSessionKeys["default"] != nil else {
            throw RemoteClientError.badResponse("session key required")
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.any),
            port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: params)
        let remoteQueue = DispatchQueue(label: "mycoder.remote.server", attributes: .concurrent)
        listener.stateUpdateHandler = { state in
            Self.appendLog("Remote listener state: \(state)")
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: remoteQueue)
            self?.receiveRemoteRequest(connection)
        }
        listener.start(queue: remoteQueue)
        remoteListener = listener
        Self.appendLog("Remote sealed listener started on \(port)")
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
            if let error { Self.appendLog("Remote receive error: \(error)") }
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
            Task { [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                let response = await self.routeRemoteRequest(
                    method: parts.first ?? "GET", body: body)
                self.reply(response, on: connection)
            }
        }
    }

    private func reply(_ response: String, on connection: NWConnection) {
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Проверяет токен внутри конверта, исполняет действие и печает ответ.
    ///
    /// - Input: метод HTTP и запечатанное тело.
    /// - Output: HTTP-ответ с запечатанным JSON.
    /// - What: открывает GCM, сверяет токен, вызывает `AppActionRouter`.
    /// - Dependencies:`RemoteCipher`, `AppActionRouter`.
    func routeRemoteRequest(method: String, body: String) async -> String {
        guard method == "POST", let key = remoteSessionKeys["default"] else {
            return remoteError(401, "session key required")
        }
        guard let payload = try? RemoteCipher.open(
            body.trimmingCharacters(in: .whitespacesAndNewlines), key: key),
              let call = try? Self.jsonObject(payload),
              let action = call["action"] as? String else {
            return remoteError(400, "invalid sealed call")
        }
        let presented = call["token"] as? String ?? ""
        let expected = RemoteMyCoderSession.token(store: remoteTokenStore)
        guard RemoteMyCoderSession.isValidToken(presented, expected: expected) else {
            return remoteError(401, "invalid remote token")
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
            answer = ["ok": false, "error": "app not ready"]
        }
        guard let sealed = try? JSONSerialization.data(withJSONObject: answer),
              let envelope = try? RemoteCipher.seal(sealed, key: key) else {
            return remoteError(500, "sealing failed")
        }
        return Self.textResponse(envelope)
    }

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

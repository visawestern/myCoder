import Foundation
import Network
import ObjectiveC

/// Удалённый доступ без системного хранилища ключей и без TLS-сертификата: обычный HTTP на 8767,
/// но всё тело — сжатый AES-128-GCM конверт. Токен и сессионный ключ
/// передаются между экземплярами myCoder вне сети (пользователь копирует их
/// из локального REST в панель второго окна).
extension MyCoderAPIServer {
    /// Потокобезопасное состояние удалённого листнера этого сервера.
    ///
    /// Хранится как associated object, потому что расширение не может
    /// добавить stored property, а `MyCoderAPIServer.swift` принадлежит
    /// другому модулю работы. Живёт ровно столько, сколько сам сервер.
    var remoteRuntime: RemoteServerRuntime {
        RemoteServerRuntime.attachLock.lock()
        defer { RemoteServerRuntime.attachLock.unlock() }
        if let existing = objc_getAssociatedObject(self, &RemoteServerRuntime.associationKey)
            as? RemoteServerRuntime {
            return existing
        }
        let created = RemoteServerRuntime()
        objc_setAssociatedObject(self, &RemoteServerRuntime.associationKey, created,
                                 .OBJC_ASSOCIATION_RETAIN)
        return created
    }

    /// Поднимает слушатель с заранее заданным сессионным ключом.
    ///
    /// - Input: порт и 16-байтный ключ (nil — уже действующий).
    /// - Output: ключ, который реально принимает листнер. Если листнер уже
    ///   работает, переданный ключ игнорируется и возвращается действующий —
    ///   иначе вызывающий раздал бы ключ, который сервер не примет.
    /// - What: принимает только запечатанные call-запросы; при `.failed`
    ///   (порт занят) или `.cancelled` листнер сбрасывается, и следующий
    ///   старт поднимает новый.
    /// - Dependencies: Network.framework, RemoteCipher, UserDefaults-токен.
    @discardableResult
    func startRemote(port: UInt16 = RemoteMyCoderSession.tlsPort,
                     sessionKey: Data? = nil) throws -> Data {
        let runtime = remoteRuntime
        if let sessionKey, sessionKey.count != 16 {
            throw RemoteClientError.badResponse("session key must be 16 bytes")
        }
        if let active = runtime.activeKeyIfListening() { return active }
        guard let key = sessionKey ?? runtime.sessionKey else {
            throw RemoteClientError.badResponse("session key required")
        }
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw RemoteClientError.badResponse("invalid port \(port)")
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.any), port: endpointPort)
        let listener = try NWListener(using: params)
        // Серийная очередь: обработчики одного соединения и состояния
        // листнера не исполняются параллельно; сами действия идут в Task.
        let remoteQueue = DispatchQueue(label: "mycoder.remote.server")
        listener.stateUpdateHandler = { [weak runtime, weak listener] state in
            Self.appendLog("Remote listener state: \(state)")
            guard let runtime, let listener else { return }
            switch state {
            case .failed(let error):
                Self.appendLog("Remote listener failed on \(port): \(error)")
                // Ключ остаётся: сбрасываем только листнер, чтобы следующий
                // старт поднял новый вместо тихого no-op.
                runtime.detach(listener, clearKey: false)
                listener.cancel()
            case .cancelled:
                runtime.detach(listener, clearKey: true)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            connection.start(queue: remoteQueue)
            let reader = RemoteRequestReader(connection: connection)
            let timeout = self.remoteRuntime.readTimeout
            remoteQueue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard reader.finishReading() else { return }
                Self.appendLog("Remote request read timed out after \(timeout) s")
                guard let self else {
                    connection.cancel()
                    return
                }
                self.reply(self.remoteError(408, "request read timed out"), on: connection)
            }
            self.receiveRemoteRequest(reader)
        }
        runtime.attach(listener, key: key)
        // Зеркало для `stop()` из MyCoderAPIServer.swift: его cancel()
        // приходит сюда как `.cancelled` и сбрасывает runtime.
        remoteListener = listener
        listener.start(queue: remoteQueue)
        Self.appendLog("Remote sealed listener started on \(port)")
        return key
    }

    func stopRemote() {
        let listener = remoteRuntime.reset()
        listener?.cancel()
        remoteListener?.cancel()
        remoteListener = nil
    }

    /// Читает один запрос. Таймаут (`readTimeout`) действует только до
    /// получения полного тела: после маршрутизации долгие действия
    /// (ceo.acceptSpec, send-and-wait, screenshot) не обрываются.
    private func receiveRemoteRequest(_ reader: RemoteRequestReader) {
        let connection = reader.connection
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            guard !reader.isFinished else { return }
            if let error { Self.appendLog("Remote receive error: \(error)") }
            if let data, !data.isEmpty { reader.buffer.append(data) }
            let buffer = reader.buffer
            guard buffer.count <= Self.remoteMaxRequestBytes else {
                self.finish(reader, with: self.remoteError(413, "payload too large"))
                return
            }
            guard let separator = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                self.continueOrDrop(reader, isComplete: isComplete || error != nil)
                return
            }
            let header = String(decoding: buffer[buffer.startIndex..<separator.lowerBound], as: UTF8.self)
            let length = Self.contentLength(in: header)
            guard length >= 0 else {
                self.finish(reader, with: self.remoteError(400, "invalid Content-Length"))
                return
            }
            guard length <= Self.remoteMaxRequestBytes else {
                self.finish(reader, with: self.remoteError(413, "payload too large"))
                return
            }
            let bodyStart = separator.upperBound
            guard buffer.endIndex - bodyStart >= length else {
                self.continueOrDrop(reader, isComplete: isComplete || error != nil)
                return
            }
            guard reader.finishReading() else { return }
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

    static let remoteMaxRequestBytes = 4 * 1024 * 1024

    private func continueOrDrop(_ reader: RemoteRequestReader, isComplete: Bool) {
        if isComplete {
            if reader.finishReading() { reader.connection.cancel() }
        } else {
            receiveRemoteRequest(reader)
        }
    }

    private func finish(_ reader: RemoteRequestReader, with response: String) {
        guard reader.finishReading() else { return }
        reply(response, on: reader.connection)
    }

    private func reply(_ response: String, on connection: NWConnection) {
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Проверяет токен и свежесть внутри конверта, исполняет действие и печатает ответ.
    ///
    /// - Input: метод HTTP и запечатанное тело.
    /// - Output: HTTP-ответ с запечатанным JSON.
    /// - What: открывает GCM, сверяет токен, затем `ts` (±10 мин) и
    ///   одноразовый `nonce` — повтор перехваченного конверта отвергается
    ///   без исполнения; вызывает `AppActionRouter` (любое действие).
    /// - Dependencies: `RemoteCipher`, `RemoteReplayGuard`, `AppActionRouter`.
    func routeRemoteRequest(method: String, body: String) async -> String {
        let runtime = remoteRuntime
        guard method == "POST", let key = runtime.sessionKey else {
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
        if let rejection = runtime.freshnessRejection(for: call) {
            Self.appendLog("Remote call rejected: \(rejection)")
            return remoteError(401, rejection)
        }
        let params = call["params"] as? [String: Any] ?? [:]
        let answer: [String: Any]
        do {
            var result: [String: Any]
            if let performer = runtime.actionPerformer {
                result = try await performer(action, params)
            } else if let appState = await Self.mainRead({ __myCoderAppState }) {
                result = try await AppActionRouter.shared.perform(
                    action: action, params: params, appState: appState)
            } else {
                result = ["ok": false, "error": "app not ready"]
            }
            if result["ok"] as? Bool == nil { result["ok"] = true }
            answer = result
        } catch {
            answer = ["ok": false, "error": error.localizedDescription]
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
        case 408: reason = "Request Timeout"
        case 413: reason = "Payload Too Large"
        default: reason = "Internal Server Error"
        }
        let object: [String: Any] = ["ok": false, "error": message]
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? #"{"error":"error","ok":false}"#
        return "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }
}

/// Буфер и флаг фазы чтения одного соединения: накапливает байты без
/// копирования на каждой итерации и гарантирует, что таймаут чтения и
/// маршрутизация не сработают оба.
final class RemoteRequestReader: @unchecked Sendable {
    let connection: NWConnection
    /// Трогается только из callback'ов `receive` — они идут по одному.
    var buffer = Data()
    private let lock = NSLock()
    private var finished = false

    init(connection: NWConnection) { self.connection = connection }

    var isFinished: Bool {
        lock.lock(); defer { lock.unlock() }
        return finished
    }

    /// Закрывает фазу чтения. true — только для первого вызова.
    func finishReading() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        return true
    }
}

/// Защищённое блокировкой состояние удалённого листнера: активный
/// листнер, сессионный ключ, защита от повтора и тестовые швы.
final class RemoteServerRuntime: @unchecked Sendable {
    static var associationKey: UInt8 = 0
    static let attachLock = NSLock()

    private let lock = NSLock()
    private var listener: NWListener?
    private var key: Data?
    private var clockStorage: () -> Date = Date.init
    private var readTimeoutStorage: TimeInterval = 30
    private var performerStorage: ((String, [String: Any]) async throws -> [String: Any])?
    let replayGuard = RemoteReplayGuard()

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    /// Часы для проверки `ts` (тесты подменяют).
    var clock: () -> Date {
        get { locked { clockStorage } }
        set { locked { clockStorage = newValue } }
    }

    /// Предел фазы чтения запроса (от accept до полного тела).
    var readTimeout: TimeInterval {
        get { locked { readTimeoutStorage } }
        set { locked { readTimeoutStorage = newValue } }
    }

    /// DI-шов: тесты считают исполненные действия без `AppState`.
    var actionPerformer: ((String, [String: Any]) async throws -> [String: Any])? {
        get { locked { performerStorage } }
        set { locked { performerStorage = newValue } }
    }

    var sessionKey: Data? { locked { key } }
    var isListening: Bool { locked { listener != nil } }

    func activeKeyIfListening() -> Data? {
        locked { listener != nil ? key : nil }
    }

    func attach(_ listener: NWListener, key: Data) {
        locked {
            self.listener = listener
            self.key = key
        }
    }

    /// Сбрасывает только если это всё ещё текущий листнер (старый
    /// `.cancelled` не должен снести только что поднятый новый).
    /// `clearKey: false` — сбой (порт занят): ключ не трогаем.
    func detach(_ candidate: NWListener, clearKey: Bool) {
        locked {
            guard listener === candidate else { return }
            listener = nil
            if clearKey { key = nil }
        }
    }

    func reset() -> NWListener? {
        locked {
            let old = listener
            listener = nil
            key = nil
            return old
        }
    }

    /// Проверяет `ts`/`nonce` вызова. nil — вызов свежий и nonce записан.
    func freshnessRejection(for call: [String: Any]) -> String? {
        let now = clock()
        guard let ts = (call["ts"] as? NSNumber)?.doubleValue else {
            return "replay protection: missing ts"
        }
        guard let nonce = call["nonce"] as? String, !nonce.isEmpty, nonce.count <= 128 else {
            return "replay protection: missing nonce"
        }
        let skew = now.timeIntervalSince1970 - ts
        guard abs(skew) <= RemoteReplayGuard.window else {
            return "clock skew too large: \(Int(skew.rounded())) s (allowed ±\(Int(RemoteReplayGuard.window)) s); sync the clocks of both machines"
        }
        guard replayGuard.register(nonce, now: now) else {
            return "replay detected: nonce already used"
        }
        return nil
    }
}

/// Ограниченный кэш увиденных nonce. Запись хранится `retention`
/// (2 окна: вызов с `ts` из будущего остаётся валидным до now+2·window),
/// поэтому забытый nonce уже не пройдёт проверку `ts`. При переполнении
/// кэш отказывает (fail-closed), а не вытесняет записи.
final class RemoteReplayGuard: @unchecked Sendable {
    static let window: TimeInterval = 600
    static let retention: TimeInterval = 2 * window

    private let lock = NSLock()
    private var seen: [String: Date] = [:]
    private let capacity: Int

    init(capacity: Int = 100_000) { self.capacity = capacity }

    /// true — nonce новый и записан; false — повтор или кэш переполнен.
    func register(_ nonce: String, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let expiry = seen[nonce], expiry > now { return false }
        if seen.count >= capacity {
            seen = seen.filter { $0.value > now }
            guard seen.count < capacity else { return false }
        }
        seen[nonce] = now.addingTimeInterval(Self.retention)
        return true
    }
}

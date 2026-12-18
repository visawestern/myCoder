import Foundation
import Network
import ObjectiveC
import Synchronization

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
    package var remoteRuntime: RemoteServerRuntime {
        RemoteServerRuntime.attachLock.withLock { _ in
            if let existing = objc_getAssociatedObject(self, &RemoteServerRuntime.associationKey)
                as? RemoteServerRuntime {
                return existing
            }
            let created = RemoteServerRuntime()
            objc_setAssociatedObject(self, &RemoteServerRuntime.associationKey, created,
                                     .OBJC_ASSOCIATION_RETAIN)
            return created
        }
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
    package func startRemote(port: UInt16 = RemoteMyCoderSession.tlsPort,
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

    /// Останавливает удалённый листнер и сбрасывает его состояние.
    ///
    /// - Input: нет.
    /// - Output: нет (эффект: листнер отменён, ключ сессии забыт).
    /// - What: `reset()` обнуляет листнер и сессионный ключ в `RemoteServerRuntime` и возвращает старый листнер, который отменяется; затем отменяется и зеркало `remoteListener` из `MyCoderAPIServer.swift`. Повторный вызов безопасен (всё уже nil). Следующий `startRemote` потребует новый ключ.
    /// - Dependencies: `RemoteServerRuntime`, Network.framework (`NWListener`).
    package func stopRemote() {
        let listener = remoteRuntime.reset()
        listener?.cancel()
        remoteListener?.cancel()
        remoteListener = nil
    }

    /// Читает один запрос. Таймаут (`readTimeout`) действует только до
    /// получения полного тела: после маршрутизации долгие действия
    /// (ceo.acceptSpec, send-and-wait, screenshot) не обрываются.
    /// - Input: `reader` — RemoteRequestReader
    /// - Output: нет
    /// - What: Читает один запрос. Таймаут (`readTimeout`) действует только до получения полного тела: после маршрутизации долгие действия (ceo.acceptSpec, send-and-wait, screenshot) не обрываются.
    /// - Dependencies: `RemoteRequestReader`, `Remote`, `UTF8.self`, `Content`, `Length`, `GET`
    private func receiveRemoteRequest(_ reader: RemoteRequestReader) {
        let connection = reader.connection
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            guard !reader.isFinished else { return }
            if let error { Self.appendLog("Remote receive error: \(error)") }
            let buffer = reader.append(data)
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

    package static let remoteMaxRequestBytes = 4 * 1024 * 1024

    /// Продолжает чтение запроса или закрывает соединение, если данных больше не будет.
    ///
    /// - Input: читатель запроса и флаг `isComplete` (пир закрыл поток или случилась ошибка приёма).
    /// - Output: нет.
    /// - What: если поток завершён, закрывает фазу чтения (`finishReading`) и отменяет соединение без ответа — неполный запрос молча отбрасывается; иначе снова вызывает `receiveRemoteRequest`. Если фазу уже закрыл таймаут (30 с) или маршрутизация, соединение не трогается.
    /// - Dependencies: `RemoteRequestReader`, `NWConnection`.
    private func continueOrDrop(_ reader: RemoteRequestReader, isComplete: Bool) {
        if isComplete {
            if reader.finishReading() { reader.connection.cancel() }
        } else {
            receiveRemoteRequest(reader)
        }
    }

    /// Однократно отправляет ответ и закрывает соединение.
    ///
    /// - Input: читатель запроса и готовая HTTP-строка ответа.
    /// - Output: нет (эффект: ответ уходит в сокет, соединение отменяется).
    /// - What: срабатывает только если `finishReading()` вернул true — то есть таймаут чтения и ошибка не ответили раньше; иначе ответ игнорируется, гонок двойного ответа нет.
    /// - Dependencies: `RemoteRequestReader`, `reply(_:on:)`.
    private func finish(_ reader: RemoteRequestReader, with response: String) {
        guard reader.finishReading() else { return }
        reply(response, on: reader.connection)
    }

    /// Пишет HTTP-ответ в соединение и отменяет его после отправки.
    ///
    /// - Input: строка ответа и соединение `NWConnection`.
    /// - Output: нет.
    /// - What: отправляет UTF-8 байты ответа; после `contentProcessed` вызывает `connection.cancel()` — keep-alive не используется, одно соединение — один запрос.
    /// - Dependencies: Network.framework.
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
    ///   без исполнения; вызывает `AppActionRouter` с каналом .remote
    ///   (deny by default: мутации и неизвестное отклоняются до диспетча).
    /// - Dependencies: `RemoteCipher`, `RemoteReplayGuard`, `AppActionRouter`.
    package func routeRemoteRequest(method: String, body: String) async -> String {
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
            } else if let appState = await Self.mainRead({ currentAppState() }) {
                result = try await AppActionRouter.shared.perform(
                    action: action, params: params, appState: appState, source: .remote)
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

    /// Достаёт значение HTTP-заголовка по имени без учёта регистра.
    ///
    /// - Input: имя заголовка и текст блока заголовков (строки через CRLF).
    /// - Output: значение без пробелов по краям или пустая строка, если заголовка нет.
    /// - What: делит каждую строку по первому двоеточию, сравнивает имя в нижнем регистре; при отсутствии или неверном формате строки продолжает поиск, первое совпадение побеждает.
    /// - Dependencies: нет.
    package static func header(_ name: String, in header: String) -> String {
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

    /// Разбирает JSON-данные в словарь.
    ///
    /// - Input: байты JSON.
    /// - Output: словарь `[String: Any]`.
    /// - What: бросает `RemoteClientError.badResponse("expected JSON object")`, если JSON невалиден или корень не объект (массив, число и т. п.).
    /// - Dependencies: Foundation (`JSONSerialization`), `RemoteClientError`.
    package static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw RemoteClientError.badResponse("expected JSON object")
        }
        return dictionary
    }

    /// Оборачивает текст в HTTP 200 с `text/plain`.
    ///
    /// - Input: текст (запечатанный конверт `v1.nonce.ct`).
    /// - Output: полная HTTP/1.1-строка ответа с `Content-Length` в байтах UTF-8.
    /// - What: считает длину по `utf8.count`, а не по числу символов, чтобы заголовок совпал с телом.
    /// - Dependencies: нет.
    package static func textResponse(_ text: String) -> String {
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(text.utf8.count)\r\n\r\n\(text)"
    }

    /// Формирует HTTP-ответ с ошибкой в открытом JSON.
    ///
    /// - Input: HTTP-статус и текст ошибки.
    /// - Output: HTTP/1.1-ответ с телом `{"error":..., "ok":false}` (ключи отсортированы).
    /// - What: известные статусы 400/401/404/408/413 получают свою причину, остальные — «Internal Server Error»; тело открытое и не содержит секретов (клиент показывает его пользователю). Если сериализация не удалась, используется запасной JSON.
    /// - Dependencies: Foundation (`JSONSerialization`).
    package func remoteError(_ status: Int, _ message: String) -> String {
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

/// Буфер и флаг фазы чтения одного соединения: гарантирует, что таймаут
/// чтения и маршрутизация не сработают оба. Буфер и флаг под одним `Mutex`
/// (книга, п. 4.2): класс `Sendable` без `@unchecked`.
package final class RemoteRequestReader: Sendable {
    private struct State: Sendable {
        var buffer = Data()
        var finished = false
    }

    package let connection: NWConnection
    private let state = Mutex(State())

    package init(connection: NWConnection) { self.connection = connection }

    package var isFinished: Bool { state.withLock { $0.finished } }

    /// Накопленные байты запроса.
    package var buffer: Data { state.withLock { $0.buffer } }

    /// Дописывает очередную порцию из `receive`.
    ///
    /// - Input: данные из callback'а `receive` (nil или пустые — ничего не дописывается).
    /// - Output: весь накопленный буфер после дописывания.
    /// - What: дописывание и снимок — одна секция, поэтому снимок всегда полный.
    /// - Dependencies: `Mutex`.
    package func append(_ data: Data?) -> Data {
        state.withLock { state in
            if let data, !data.isEmpty { state.buffer.append(data) }
            return state.buffer
        }
    }

    /// Закрывает фазу чтения. true — только для первого вызова.
    ///
    /// - Input: нет.
    /// - Output: true для первого вызова, затем false.
    /// - What: проверка и установка флага — одна секция.
    /// - Dependencies: `Mutex`.
    package func finishReading() -> Bool {
        state.withLock { state in
            guard !state.finished else { return false }
            state.finished = true
            return true
        }
    }
}

/// Состояние удалённого листнера под одним `Mutex` (книга, п. 4.2):
/// активный листнер, сессионный ключ, защита от повтора и тестовые швы.
package final class RemoteServerRuntime: Sendable {
    /// Ключ associated object; `&` требует изменяемую переменную, само
    /// значение никогда не меняется и не читается.
    nonisolated(unsafe) package static var associationKey: UInt8 = 0
    /// Сериализует первое создание рантайма для сервера.
    package static let attachLock = Mutex(())

    /// Действие удалённого вызова (DI-шов для тестов).
    package typealias ActionPerformer = @Sendable (String, [String: Any]) async throws -> [String: Any]

    /// Изменяемая часть рантайма; живёт только внутри `Mutex`.
    private struct State: Sendable {
        var listener: NWListener?
        var key: Data?
        var clock: @Sendable () -> Date = { Date() }
        var readTimeout: TimeInterval = 30
        var performer: ActionPerformer?
    }

    private let state = Mutex(State())
    package let replayGuard = RemoteReplayGuard()

    package init() {}

    /// Часы для проверки `ts` (тесты подменяют).
    package var clock: @Sendable () -> Date {
        get { state.withLock { $0.clock } }
        set { state.withLock { $0.clock = newValue } }
    }

    /// Предел фазы чтения запроса (от accept до полного тела).
    package var readTimeout: TimeInterval {
        get { state.withLock { $0.readTimeout } }
        set { state.withLock { $0.readTimeout = newValue } }
    }

    /// DI-шов: тесты считают исполненные действия без `AppState`.
    package var actionPerformer: ActionPerformer? {
        get { state.withLock { $0.performer } }
        set { state.withLock { $0.performer = newValue } }
    }

    package var sessionKey: Data? { state.withLock { $0.key } }
    package var isListening: Bool { state.withLock { $0.listener != nil } }
    /// Фактический порт активного листнера (при `startRemote(port: 0)` — выданный ОС); nil до `.ready` и без листнера.
    package var boundPort: UInt16? { state.withLock { $0.listener?.port?.rawValue } }

    /// Отдаёт ключ сессии, только если листнер сейчас работает.
    ///
    /// - Input: нет.
    /// - Output: 16-байтный ключ или nil, если листнер не поднят.
    /// - What: даёт `startRemote` идемпотентность: повторный старт возвращает действующий ключ и не выдаёт новый, который сервер отверг бы.
    /// - Dependencies: `Mutex` состояния.
    package func activeKeyIfListening() -> Data? {
        state.withLock { $0.listener != nil ? $0.key : nil }
    }

    /// Запоминает активный листнер и ключ сессии.
    ///
    /// - Input: листнер `NWListener` и 16-байтный ключ.
    /// - Output: нет.
    /// - What: атомарно записывает оба значения; прежний листнер не отменяется (это делает вызывающий).
    /// - Dependencies: `Mutex` состояния.
    package func attach(_ listener: NWListener, key: Data) {
        state.withLock { state in
            state.listener = listener
            state.key = key
        }
    }

    /// Сбрасывает только если это всё ещё текущий листнер (старый
    /// `.cancelled` не должен снести только что поднятый новый).
    /// `clearKey: false` — сбой (порт занят): ключ не трогаем.
    ///
    /// - Input: листнер-кандидат, сбрасывать ли ключ.
    /// - Output: нет.
    /// - What: сравнение и сброс — одна секция.
    /// - Dependencies: `Mutex` состояния.
    package func detach(_ candidate: NWListener, clearKey: Bool) {
        state.withLock { state in
            guard state.listener === candidate else { return }
            state.listener = nil
            if clearKey { state.key = nil }
        }
    }

    /// Сбрасывает листнер и ключ сессии, возвращая прежний листнер.
    ///
    /// - Input: нет.
    /// - Output: прежний `NWListener` или nil, если его не было.
    /// - What: атомарно обнуляет и листнер, и ключ; отмена листнера остаётся на вызывающем (`stopRemote`).
    /// - Dependencies: `Mutex` состояния.
    package func reset() -> NWListener? {
        state.withLock { state in
            let old = state.listener
            state.listener = nil
            state.key = nil
            return old
        }
    }

    /// Проверяет `ts`/`nonce` вызова. nil — вызов свежий и nonce записан.
    /// - Input: `call` — [String: Any]
    /// - Output: String?
    /// - What: Проверяет `ts`/`nonce` вызова. nil — вызов свежий и nonce записан.
    /// - Dependencies: `NSNumber`, `RemoteReplayGuard.window`
    package func freshnessRejection(for call: [String: Any]) -> String? {
        let now = clock()
        guard let ts = (call["ts"] as? NSNumber)?.doubleValue, ts.isFinite else {
            return "replay protection: missing ts"
        }
        guard let nonce = call["nonce"] as? String, !nonce.isEmpty, nonce.count <= 128 else {
            return "replay protection: missing nonce"
        }
        let skew = now.timeIntervalSince1970 - ts
        guard abs(skew) <= RemoteReplayGuard.window else {
            // `%.0f`, not `Int(_:)`: a huge `ts` from the caller must not
            // trap the server (audit 2026-12-11, F54).
            return "clock skew too large: \(String(format: "%.0f", skew)) s (allowed ±\(Int(RemoteReplayGuard.window)) s); sync the clocks of both machines"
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
/// Кэш под `Mutex` (книга, п. 4.2).
package final class RemoteReplayGuard: Sendable {
    package static let window: TimeInterval = 600
    package static let retention: TimeInterval = 2 * window

    private let seen = Mutex<[String: Date]>([:])
    private let capacity: Int

    package init(capacity: Int = 100_000) { self.capacity = capacity }

    /// true — nonce новый и записан; false — повтор или кэш переполнен.
    ///
    /// - Input: nonce вызова и текущее время.
    /// - Output: true — записан, false — повтор или переполнение.
    /// - What: проверка, чистка просроченных и запись — одна секция.
    /// - Dependencies: `Mutex`.
    package func register(_ nonce: String, now: Date) -> Bool {
        seen.withLock { seen in
            if let expiry = seen[nonce], expiry > now { return false }
            if seen.count >= capacity {
                seen = seen.filter { $0.value > now }
                guard seen.count < capacity else { return false }
            }
            seen[nonce] = now.addingTimeInterval(Self.retention)
            return true
        }
    }
}

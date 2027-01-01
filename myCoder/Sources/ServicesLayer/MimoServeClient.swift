import Foundation

import MyCoderCore
import MyCoderStorage
/// Captured Serve requests must not silently retarget themselves to another
/// host or path through a URLSession redirect. Nil authorization keeps the
/// existing uncaptured transport's redirect policy unchanged.
final class CapturedServeNoRedirect: NSObject, URLSessionTaskDelegate {
    /// - Input: existing optional physical owner authorization.
    /// - Output: per-task no-follow delegate only for an owned attempt.
    /// - What: never introduce a global session or change the legacy nil path.
    /// - Dependencies: URLSessionTaskDelegate.
    static func delegate(for authorize: DirectRequestDispatch.Authorization?) -> CapturedServeNoRedirect? {
        guard authorize != nil else { return nil }
        return CapturedServeNoRedirect()
    }

    /// - Input: redirect proposed by the network stack for this exact task.
    /// - Output: nil, no redirected request.
    /// - What: preserve the captured original endpoint and body.
    /// - Dependencies: URLSessionTaskDelegate.
    func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}

// MARK: - Endpoint

// MARK: - Client

open class MimoServeClient {
    /// Таймаут запроса старых сообщений: должен быть меньше, чем время
    /// терпения пользователя, иначе индикатор загрузки висит в чате.
    package static let historyTimeout: TimeInterval = 8

    package let host: String
    package let port: Int

    private let session: URLSession
    /// Отдельная сессия для хода модели: `session` с 10-секундным fail-fast
    /// нужна health/history, но она же обрывала медленный ответ. Ждём столько,
    /// сколько нужно серверу (owner directive 2026-12-03).
    private let longRunningSession: URLSession
    /// Сколько клиент ждёт ответ модели. Тесты и диагностика читают
    /// фактическую конфигурацию долгоживущей сессии, а не копию константы.
    package var modelTurnTimeout: TimeInterval {
        longRunningSession.configuration.timeoutIntervalForRequest
    }

    private let decoder: JSONDecoder

    /// - Parameter session: injected transport for hermetic tests. Production
    ///   passes nil and keeps the real URLSession (with the fail-fast timeout).
    public init(host: String = "127.0.0.1", port: Int = 0, requestTimeout: TimeInterval = 10,
         session: URLSession? = nil) {
        self.host = host
        self.port = port
        if let session {
            self.session = session
            self.longRunningSession = session
        } else {
            (self.session, self.longRunningSession) = Self.makeSessions(requestTimeout: requestTimeout) {
                URLSession(configuration: $0)
            }
        }
        self.decoder = JSONDecoder()
    }

    /// - Input: host, port, fast timeout and a session factory.
    /// - Output: client with its normal split session policy.
    /// - What: allows hermetic URLProtocol tests without sharing the two sessions.
    /// - Dependencies: `makeSessions`.
    package init(host: String, port: Int, requestTimeout: TimeInterval,
                 sessionFactory: (URLSessionConfiguration) -> URLSession) {
        self.host = host
        self.port = port
        (self.session, self.longRunningSession) = Self.makeSessions(requestTimeout: requestTimeout, make: sessionFactory)
        self.decoder = JSONDecoder()
    }

    /// - Input: fast timeout and a factory.
    /// - Output: fail-fast session and long-running model session, in that order.
    /// - What: offline servers must not stall history; model turns wait on the server.
    /// - Dependencies: `URLSessionConfiguration`, `ChatNetworkTimeouts`.
    private static func makeSessions(requestTimeout: TimeInterval,
                                     make: (URLSessionConfiguration) -> URLSession) -> (URLSession, URLSession) {
        let fast = URLSessionConfiguration.default
        fast.timeoutIntervalForRequest = requestTimeout
        fast.timeoutIntervalForResource = requestTimeout + 5
        let model = URLSessionConfiguration.default
        model.timeoutIntervalForRequest = ChatNetworkTimeouts.noTimeout
        model.timeoutIntervalForResource = ChatNetworkTimeouts.noTimeout
        return (make(fast), make(model))
    }

    package var baseURL: URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        return components.url!
    }

    /// - Input: endpoint.
    /// - Output: полный URL с query.
    /// - What: добавляет путь и query-параметры к baseURL.
    /// - Dependencies: `MimoEndpoint.queryItems`, `baseURL`.
    package func url(for endpoint: MimoEndpoint) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(endpoint.path), resolvingAgainstBaseURL: false)!
        components.queryItems = endpoint.queryItems()
        return components.url!
    }

    // MARK: - API Methods

    /// - Input: нет.
    /// - Output: ответ health.
    /// - What: GET `.health`.
    /// - Dependencies: `get`.
    package func health() async throws -> MimoHealthResponse {
        try await get(.health)
    }

    /// - Input: нет.
    /// - Output: текущий проект.
    /// - What: GET `.projectCurrent`.
    /// - Dependencies: `get`.
    package func projectCurrent() async throws -> MimoProjectResponse {
        try await get(.projectCurrent)
    }

    /// - Input: нет.
    /// - Output: список сессий.
    /// - What: GET `.sessions`.
    /// - Dependencies: `get`.
    open func sessions() async throws -> [MimoSessionResponse] {
        try await get(.sessions)
    }

    /// - Input: id сессии.
    /// - Output: статус сессии.
    /// - What: GET `.sessionStatus(id)`.
    /// - Dependencies: `get`.
    package func sessionStatus(id: String) async throws -> MimoSessionStatusResponse {
        try await get(.sessionStatus(id))
    }

    /// - Input: нет.
    /// - Output: провайдеры.
    /// - What: GET `.configProviders` и разворачивает wrapper.
    /// - Dependencies: `get`, `MimoProvidersWrapper`.
    package func providers() async throws -> [MimoProviderResponse] {
        let response: MimoProvidersWrapper = try await get(.configProviders)
        return response.providers
    }

    /// - Input: путь.
    /// - Output: содержимое файла.
    /// - What: GET `.fileContent(path)`.
    /// - Dependencies: `get`.
    package func fileContent(path: String) async throws -> MimoFileContentResponse {
        try await get(.fileContent(path))
    }

    /// - Input: путь.
    /// - Output: статус файла.
    /// - What: GET `.fileStatus(path)`.
    /// - Dependencies: `get`.
    package func fileStatus(path: String) async throws -> MimoFileStatusResponse {
        try await get(.fileStatus(path))
    }

    /// - Input: нет.
    /// - Output: сессия синхронизации.
    /// - What: POST `.syncStart`.
    /// - Dependencies: `post`.
    package func syncStart() async throws -> MimoSessionResponse {
        try await post(.syncStart)
    }

    /// - Input: сообщение.
    /// - Output: сессия.
    /// - What: POST syncStart с prompt и fallback-сессией при пустом ответе.
    /// - Dependencies: `postSyncStart`, `SyncStartRequest`, `MimoSessionResponse`.
    package func syncStart(message: String) async throws -> MimoSessionResponse {
        let response: SyncStartResponse = try await postSyncStart(body: SyncStartRequest(prompt: message))
        return response.session ?? MimoSessionResponse(
            id: UUID().uuidString, slug: "", projectID: "", directory: "",
            title: message, version: "1.0", summary: nil,
            time: MimoTimeRange(created: Int64(Date().timeIntervalSince1970), updated: Int64(Date().timeIntervalSince1970)),
            project: nil, parentID: nil
        )
    }

    /// - Input: сообщение и файлы.
    /// - Output: сессия.
    /// - What: POST syncStart с prompt/files и fallback-сессией.
    /// - Dependencies: `postSyncStart`, `SyncStartRequest`.
    package func syncStart(message: String, files: [String]) async throws -> MimoSessionResponse {
        let response: SyncStartResponse = try await postSyncStart(body: SyncStartRequest(prompt: message, files: files))
        return response.session ?? MimoSessionResponse(
            id: UUID().uuidString, slug: "", projectID: "", directory: "",
            title: message, version: "1.0", summary: nil,
            time: MimoTimeRange(created: Int64(Date().timeIntervalSince1970), updated: Int64(Date().timeIntervalSince1970)),
            project: nil, parentID: nil
        )
    }
    
    // MARK: - Real Session API
    
    /// - Input: заголовок.
    /// - Output: созданная сессия.
    /// - What: POST `.createSession` с title.
    /// - Dependencies: `post`.
    package func createSession(title: String,
        authorizeDispatch: DirectRequestDispatch.Authorization? = nil) async throws -> MimoSessionCreateResponse {
        try await post(.createSession, body: ["title": title], authorizeDispatch: authorizeDispatch)
    }
    
    /// - Input: сессия, части, опции, параметры модели и приёмник диагностических метаданных.
    /// - Output: сообщения ответа.
    /// - What: отправляет полное тело модели, но в диагностике оставляет только число байт.
    /// - Dependencies: `MimoEndpoint`, `MessageSendOptions`, `StreamDiagnostics`.
    package func sendMessage(
        sessionID: String,
        parts: [MessageContentPart],
        options: MessageSendOptions,
        parameters: ModelCallParameters = ModelCallParameters(),
        authorizeDispatch: DirectRequestDispatch.Authorization? = nil,
        recordRequestTrace: @Sendable (String) -> Void = { StreamDiagnostics.log($0) }
    ) async throws -> [MimoMessageResponse] {
        let data = try options.requestBody(parts: parts, parameters: parameters).encoded()
        let url = url(for: .sessionPrompt(sessionID))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = data
        // Model generation is long-running: use the dedicated session that
        // waits for the server instead of the 10s fail-fast session.
        let responseData: Data
        let response: URLResponse
        if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
        recordRequestTrace("[MiMo REQ] POST bodyBytes=\(data.count)")
        if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
        do {
            (responseData, response) = try await longRunningSession.data(for: request,
                delegate: CapturedServeNoRedirect.delegate(for: authorizeDispatch))
        } catch {
            if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
            if ServeTransportFailureLogic.isConnectionFailure(error) {
                throw MimoServeError.connectionFailed
            }
            throw error
        }
        if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            if code == 409 {
                throw MimoServeError.sessionBusy
            }
            throw MimoServeError.httpError(
                statusCode: code,
                message: Self.errorMessage(from: responseData)
            )
        }
        
        let text = String(data: responseData, encoding: .utf8) ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == "true" { return [] }

        if let message = probe(MimoMessageResponse.self, from: responseData) {
            return [message]
        }
        if let messages = probe([MimoMessageResponse].self, from: responseData) {
            return messages
        }

        // Be tolerant of compatible serve implementations that wrap the
        // response instead of returning a bare message/array.
        if let object = JSONValue.parsedIfJSON(responseData)?.objectValue {
            for key in ["messages", "data"] {
                if let value = object[key], let decoded = probe([MimoMessageResponse].self, from: value) {
                    return decoded
                }
            }
            if let value = object["message"], let decoded = probe(MimoMessageResponse.self, from: value) {
                return [decoded]
            }
            if let answer = object["text"]?.stringValue, !answer.isEmpty {
                let info = MimoMessageInfo(id: nil, role: "assistant", agent: nil,
                                           modelID: nil, providerID: nil, variant: nil, model: nil)
                return [MimoMessageResponse(info: info, parts: [.text(answer)])]
            }
        }
        // Never include a body preview: truncation can split a sensitive value.
        AppLog.reportFailure("Decode MiMo response (\(responseData.count) bytes)", error: MimoServeError.emptyResponse)
        return []
    }

    /// - Input: id запроса и ответы.
    /// - Output: нет.
    /// - What: POST `.questionReply` с JSON-телом.
    /// - Dependencies: `url`, `URLSession`.
    package func replyToQuestion(requestID: String, answers: [[String]]) async throws {
        let url = url(for: .questionReply(requestID))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONValue.object([
            "answers": .array(answers.map { .array($0.map(JSONValue.string)) }),
        ]).encoded()

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw MimoServeError.httpError(
                statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1,
                message: Self.errorMessage(from: data)
            )
        }
    }

    /// - Input: id сессии.
    /// - Output: нет.
    /// - What: POST `.sessionAbort`.
    /// - Dependencies: `url`, `URLSession`.
    package func abortSession(id: String, authorizeDispatch: DirectRequestDispatch.Authorization? = nil) async throws {
        let url = url(for: .sessionAbort(id))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // The optional host receipt is checked at the physical boundary. Existing
        // owner-validated busy recovery keeps its original default behavior.
        try await DirectRequestDispatch.check(authorizeDispatch)
        let (_, response) = try await session.data(for: request,
            delegate: CapturedServeNoRedirect.delegate(for: authorizeDispatch))
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw MimoServeError.httpError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }
    
    /// - Input: сессия и лимит.
    /// - Output: сообщения сессии.
    /// - What: GET соответствующего endpoint-а и декодирует.
    /// - Dependencies: `get`, `MimoEndpoint`.
    open func getMessages(
        sessionID: String,
        limit: Int? = nil
    ) async throws -> [MimoMessageResponse] {
        let endpoint: MimoEndpoint
        if let limit {
            endpoint = .sessionMessagesPage(sessionID, limit: limit)
        } else {
            endpoint = .sessionMessages(sessionID)
        }
        let url = url(for: endpoint)
        // Без явного таймаута сетевой запрос на старые сообщения висел
        // минутами, и флаг isLoadingOlder навсегда залипал в UI.
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.historyTimeout
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw MimoServeError.httpError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        return try decoder.decode([MimoMessageResponse].self, from: data)
    }
    
    /// - Input: encodable-тело.
    /// - Output: ответ SyncStartResponse.
    /// - What: POST `.syncStart` с JSON-телом и декодированием.
    /// - Dependencies: `url`, `JSONEncoder`, `SyncStartResponse`.
    private func postSyncStart<B: Encodable>(body: B) async throws -> SyncStartResponse {
        let url = url(for: .syncStart)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw MimoServeError.httpError(statusCode: code)
        }
        
        let text = String(data: data, encoding: .utf8) ?? ""
        if text == "true" {
            return SyncStartResponse(success: true)
        }
        
        return try decoder.decode(SyncStartResponse.self, from: data)
    }

    /// - Input: каталог и режим.
    /// - Output: VCS-диффы.
    /// - What: GET `.vcsDiff`.
    /// - Dependencies: `get`.
    package func vcsDiff(directory: String? = nil, mode: VcsDiffMode = .git) async throws -> MimoVcsDiffResponse {
        try await get(.vcsDiff(directory: directory, mode: mode))
    }

    /// - Input: нет.
    /// - Output: глобальный конфиг.
    /// - What: GET `.globalConfig`.
    /// - Dependencies: `get`.
    package func globalConfig() async throws -> MimoConfigResponse {
        try await get(.globalConfig)
    }

    /// - Input: патч конфига.
    /// - Output: обновлённый конфиг.
    /// - What: PATCH `.globalConfig` с JSON-телом.
    /// - Dependencies: `url`, `JSONValue.encoded`, `MimoConfigResponse`.
    package func updateGlobalConfig(_ patch: JSONValue) async throws -> MimoConfigResponse {
        let url = url(for: .globalConfig)
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try patch.encoded()

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw MimoServeError.httpError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        return try decoder.decode(MimoConfigResponse.self, from: data)
    }

    // MARK: - Private

    /// - Input: endpoint.
    /// - Output: декодированный ответ.
    /// - What: GET с Accept JSON, проверкой статуса и декодированием.
    /// - Dependencies: `url`, `decoder`, `errorMessage`.
    private func get<T: Decodable>(_ endpoint: MimoEndpoint) async throws -> T {
        let url = url(for: endpoint)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw MimoServeError.httpError(statusCode: code)
        }

        return try decoder.decode(T.self, from: data)
    }

    /// - Input: endpoint.
    /// - Output: декодированный ответ.
    /// - What: POST без тела, проверка статуса и декодирование.
    /// - Dependencies: `url`, `decoder`, `errorMessage`.
    private func post<T: Decodable>(_ endpoint: MimoEndpoint) async throws -> T {
        let url = url(for: endpoint)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw MimoServeError.httpError(statusCode: code)
        }

        return try decoder.decode(T.self, from: data)
    }

    /// - Input: endpoint и тело.
    /// - Output: декодированный ответ.
    /// - What: POST с JSON-телом, проверка статуса и декодирование.
    /// - Dependencies: `url`, `JSONEncoder`, `decoder`, `errorMessage`.
    private func post<T: Decodable, B: Encodable>(_ endpoint: MimoEndpoint, body: B,
        authorizeDispatch: DirectRequestDispatch.Authorization? = nil) async throws -> T {
        let url = url(for: endpoint)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)

        if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request,
                delegate: CapturedServeNoRedirect.delegate(for: authorizeDispatch))
        } catch {
            if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
            throw error
        }
        if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw MimoServeError.httpError(statusCode: code)
        }

        return try decoder.decode(T.self, from: data)
    }

    /// - Input: тип и тело ответа.
    /// - Output: значение этого типа или nil, если тело другой формы.
    /// - What: проба формы ответа сервера; незнакомое тело пишется в лог
    ///   вызывающим кодом, поэтому несовпадение здесь не ошибка.
    /// - Dependencies: `decoder`.
    private func probe<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            return nil
        }
    }

    /// - Input: тип и вложенное значение ответа.
    /// - Output: значение этого типа или nil.
    /// - What: та же проба для части обёрнутого ответа (`messages`, `data`, `message`).
    /// - Dependencies: `JSONValue.encoded`, `probe(_:from:)`.
    private func probe<T: Decodable>(_ type: T.Type, from value: JSONValue) -> T? {
        guard value.objectValue != nil || value.arrayValue != nil else { return nil }
        do {
            return probe(type, from: try value.encoded())
        } catch {
            return nil
        }
    }

    /// - Input: тело ответа.
    /// - Output: человекочитаемое сообщение или nil.
    /// - What: разбирает `error`-массив или отдаёт текст тела.
    /// - Dependencies: `JSONValue.parsedIfJSON`.
    private static func errorMessage(from data: Data) -> String? {
        guard let json = JSONValue.parsedIfJSON(data)?.objectValue else {
            return String(data: data, encoding: .utf8) // не-JSON тело ошибки показываем текстом
        }
        if let first = json["error"]?.arrayValue?.first {
            if let message = first["message"]?.stringValue, !message.isEmpty {
                if let note = first["note"]?.stringValue, !note.isEmpty {
                    return "\(message) (\(note))"
                }
                return message
            }
        }
        if let message = json["message"]?.stringValue, !message.isEmpty {
            return message
        }
        return nil
    }
}

// MARK: - Errors

package enum MimoServeError: Error, LocalizedError {
    case httpError(statusCode: Int, message: String? = nil)
    case decodingError(Error)
    case connectionFailed
    case emptyResponse
    case sessionBusy

    package var errorDescription: String? {
        switch self {
        case .httpError(let code, let message):
            if let message, !message.isEmpty {
                return "HTTP error \(code): \(message)"
            }
            return "HTTP error \(code)"
        case .decodingError(let error):
            return "Decoding error: \(error.localizedDescription)"
        case .connectionFailed:
            return "Connection failed"
        case .emptyResponse:
            return ProviderResponseValidationLogic.emptyCompletionMessage
        case .sessionBusy:
            return "Session is busy processing another request. Please wait or stop the current generation."
        }
    }
}

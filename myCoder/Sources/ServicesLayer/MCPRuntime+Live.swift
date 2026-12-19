import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage

/// Живая сессия одного MCP-сервера (stdio-процесс или HTTP-конец).
package protocol MCPSession: AnyObject, Sendable {
    var serverID: String { get }
    /// - Input: `listTools` — нет входов.
    /// - Output: дескрипторы тулов сервера.
    /// - What: initialize + notifications/initialized + tools/list; HTTP — с сессионным id.
    /// - Dependencies: транспорт сессии.
    func listTools() throws -> [MCPToolDescriptor]
    /// - Input: `callTool` — оригинальное имя тула и типизированные аргументы.
    /// - Output: текст результата.
    /// - What: tools/call одним запросом, ответ через MCPJSONRPC.callText.
    /// - Dependencies: транспорт сессии.
    func callTool(name: String, arguments: [String: JSONValue]) throws -> String
    /// - Input: `terminate` — нет входов.
    /// - Output: нет.
    /// - What: завершает сессию (stdio-процесс или ничего для HTTP).
    /// - Dependencies: нет.
    func terminate()
}

/// Stdio MCP: JSON-RPC по строкам на stdin/stdout процесса сервера.
/// Читатель в отдельном хендлере раскладывает ответы по `id`; одна
/// outstanding-запросная пара за раз (сериализация локом) — серверы
/// однопоточны по протоколу на практике, а порядок не теряется.
///
/// Книга, п. 4.2 — одно из трёх оставшихся исключений `@unchecked Sendable`.
/// Вызов синхронный и блокирует поток до ответа сервера или таймаута; для
/// этого нужно ожидание с сигналом (`NSCondition.wait(until:)`), которого у
/// `Mutex` нет. Поэтому `pending` живёт под `condition`, а `nextID` и порядок
/// запрос/ответ — под `requestLock`; буфер stdout переведён на `Mutex`.
/// `Process`/`FileHandle` не `Sendable`, но после `init` только читаются.
/// Тест: `ServicesTests/StdioMCPSessionConcurrencyTests`.
package final class StdioMCPSession: MCPSession, @unchecked Sendable {
    package let serverID: String
    private let process = Process()
    private let inputHandle: FileHandle
    private let requestLock = NSLock()
    private let condition = NSCondition()
    private var pending: [Int: String] = [:]
    private let buffer = Mutex(Data())
    private var nextID = 1
    private let timeout: TimeInterval

    package init(server: MCPServerEntry, timeout: TimeInterval) throws {
        self.serverID = server.id
        self.timeout = timeout
        let command = server.command ?? ""
        guard !command.isEmpty else {
            throw MCPCallError.invalidResponse("у сервера \(server.id) нет command в mcp.json")
        }
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        if command.contains("/") {
            process.executableURL = URL(fileURLWithPath: command)
            process.arguments = server.args
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [command] + server.args
        }
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in server.env { environment[key] = value }
        process.environment = environment
        if let cwd = server.cwd, !cwd.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        try process.run()
        self.inputHandle = inputPipe.fileHandleForWriting
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.ingest(handle.availableData)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
    }

    /// - Input: строка stdout сервера.
    /// - Output: `id` ответа JSON-RPC или nil для уведомлений и не-JSON.
    /// - What: сервер пишет в stdout и ответы, и посторонние строки — берём только ответы.
    /// - Dependencies: `JSONValue.decode`.
    private static func responseID(of line: String) -> Int? {
        do {
            return try JSONValue.decode(Data(line.utf8))["id"]?.intValue
        } catch {
            return nil
        }
    }

    /// - Input: `ingest` — прочитанные данные stdout.
    /// - Output: нет.
    /// - What: накапливает буфер, режет по строкам и раскладывает ответы по id.
    /// - Dependencies: `Mutex` буфера, `condition`.
    private func ingest(_ data: Data) {
        guard !data.isEmpty else { return }
        let lines: [String] = buffer.withLock { buffer in
            buffer.append(data)
            var lines: [String] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                let slice = buffer[..<newline]
                buffer = buffer[(newline + 1)...]
                if let text = String(data: slice, encoding: .utf8), !text.isEmpty {
                    lines.append(text)
                }
            }
            return lines
        }
        for line in lines {
            guard let id = Self.responseID(of: line) else { continue }
            condition.lock()
            pending[id] = line
            condition.signal()
            condition.unlock()
        }
    }

    /// - Input: `writeLine` — объект JSON-RPC.
    /// - Output: нет.
    /// - What: пишет одну JSON-строку в stdin процесса.
    /// - Dependencies: нет.
    private func writeLine(_ object: JSONValue) throws {
        guard let line = MCPJSONRPC.encodeLine(object) else {
            throw MCPCallError.invalidResponse("не сериализуется запрос к \(serverID)")
        }
        let data = Data((line + "\n").utf8)
        do {
            try inputHandle.write(contentsOf: data)
        } catch {
            throw MCPCallError.timeout("канал к \(serverID) закрыт: \(error.localizedDescription)")
        }
    }

    /// - Input: `request` — метод и параметры.
    /// - Output: строка JSON-RPC ответа по id.
    /// - What: сериализованный запрос/ответ с таймаутом на NSCondition.
    /// - Dependencies: нет.
    private func request(method: String, params: [String: JSONValue]) throws -> String {
        requestLock.lock()
        defer { requestLock.unlock() }
        let id = nextID
        nextID += 1
        try writeLine(MCPJSONRPC.requestObject(id: id, method: method, params: params))
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        while pending[id] == nil {
            if !condition.wait(until: deadline) {
                condition.unlock()
                throw MCPCallError.timeout("\(serverID): нет ответа на \(method) за \(Int(timeout)) с")
            }
        }
        let response = pending.removeValue(forKey: id) ?? "{}"
        condition.unlock()
        return response
    }

    /// - Input: `notify` — метод уведомления.
    /// - Output: нет.
    /// - What: пишет уведомление без ожидания ответа.
    /// - Dependencies: нет.
    private func notify(method: String) {
        try? writeLine(MCPJSONRPC.notificationObject(method: method))
    }

    /// - Input: `handshake` — нет входов.
    /// - Output: нет.
    /// - What: initialize (protocolVersion 2025-03-26, clientInfo myCoder) + notifications/initialized.
    /// - Dependencies: request/notify.
    private func handshake() throws {
        _ = try request(method: "initialize", params: [
            "protocolVersion": "2025-03-26",
            "capabilities": [:],
            "clientInfo": ["name": "myCoder", "version": "2"]
        ])
        notify(method: "notifications/initialized")
    }

    /// - Input: `listTools` — нет входов.
    /// - Output: дескрипторы тулов сервера.
    /// - What: initialize + notifications/initialized + tools/list; HTTP — с сессионным id.
    /// - Dependencies: транспорт сессии.
    package func listTools() throws -> [MCPToolDescriptor] {
        try handshake()
        let response = try request(method: "tools/list", params: [:])
        return try MCPJSONRPC.tools(serverID: serverID, fromJSON: response)
    }

    /// - Input: `callTool` — оригинальное имя тула и типизированные аргументы.
    /// - Output: текст результата.
    /// - What: tools/call по stdio, ответ через MCPJSONRPC.callText.
    /// - Dependencies: request.
    package func callTool(name: String, arguments: [String: JSONValue]) throws -> String {
        let response = try request(method: "tools/call", params: [
            "name": .string(name),
            "arguments": .object(arguments)
        ])
        return try MCPJSONRPC.callText(fromJSON: response)
    }

    /// - Input: `terminate` — нет входов.
    /// - Output: нет.
    /// - What: завершает процесс сервера (stdio) / ничего (HTTP).
    /// - Dependencies: нет.
    package func terminate() {
        if process.isRunning { process.terminate() }
    }
}

/// HTTP MCP (streamable HTTP, напр. context7): POST JSON-RPC, ответ —
/// чистый JSON или SSE-поток; `MCP-Session-Id` сохраняется после
/// initialize и едет во всех последующих запросах.
/// Изменяемое состояние (session-id и счётчик id) под `Mutex` (книга, п. 4.2).
private final class HTTPMCPSession: MCPSession {
    private struct State: Sendable {
        var sessionID: String?
        var nextID = 1
    }

    let serverID: String
    private let endpoint: URL
    private let timeout: TimeInterval
    private let state = Mutex(State())

    init(server: MCPServerEntry, timeout: TimeInterval) throws {
        self.serverID = server.id
        self.timeout = timeout
        guard let urlString = server.url, let url = URL(string: urlString) else {
            throw MCPCallError.invalidResponse("у сервера \(server.id) нет валидного url в mcp.json")
        }
        self.endpoint = url
    }

    /// - Input: `allocateID` — нет входов.
    /// - Output: очередной id запроса.
    /// - What: атомарный инкремент под локом.
    /// - Dependencies: `Mutex`.
    private func allocateID() -> Int {
        state.withLock { state in
            let id = state.nextID
            state.nextID += 1
            return id
        }
    }

    /// - Input: `storedSessionID` — нет входов.
    /// - Output: сохранённый MCP-Session-Id или nil.
    /// - What: читает под локом.
    /// - Dependencies: `Mutex`.
    private func storedSessionID() -> String? {
        state.withLock { $0.sessionID }
    }

    /// - Input: `storeSessionID` — значение заголовка MCP-Session-Id.
    /// - Output: нет.
    /// - What: сохраняет под локом для последующих запросов.
    /// - Dependencies: `Mutex`.
    private func storeSessionID(_ value: String) {
        state.withLock { $0.sessionID = value }
    }

    /// - Input: `perform` — объект JSON-RPC запроса.
    /// - Output: тело ответа строкой.
    /// - What: POST с Accept/Content-Type/Protocol-Version; забирает session-id и проверяет HTTP-статус.
    /// - Dependencies: URLSession.
    private func perform(object: JSONValue) async throws -> String {
        let body: Data
        do {
            body = try object.encoded()
        } catch {
            throw MCPCallError.invalidResponse("не сериализуется запрос к \(serverID)")
        }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("2025-03-26", forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID = storedSessionID() {
            request.setValue(sessionID, forHTTPHeaderField: "MCP-Session-Id")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            for (key, value) in http.allHeaderFields {
                if "\(key)".caseInsensitiveCompare("MCP-Session-Id") == .orderedSame,
                   let value = value as? String {
                    storeSessionID(value)
                }
            }
            guard (200..<300).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? ""
                throw MCPCallError.serverMessage("HTTP \(http.statusCode) от \(serverID): \(String(text.prefix(300)))")
            }
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// - Input: `rpc` — метод и параметры или готовый объект.
    /// - Output: строка payload ответа.
    /// - What: синхронный мост поверх async HTTP через semaphore.
    /// - Dependencies: perform.
    private func rpc(method: String, params: [String: JSONValue]) throws -> String {
        let object = MCPJSONRPC.requestObject(id: allocateID(), method: method, params: params)
        var outcome: Result<String, Error>?
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            do {
                outcome = .success(try await self.perform(object: object))
            } catch {
                outcome = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        switch outcome {
        case .success(let body): return MCPJSONRPC.extractingPayload(fromHTTPBody: body)
        case .failure(let error): throw error
        case nil: throw MCPCallError.timeout("\(serverID): нет ответа на \(method)")
        }
    }

    /// - Input: `notify` — метод уведомления.
    /// - Output: нет.
    /// - What: пишет уведомление без ожидания ответа.
    /// - Dependencies: нет.
    private func notify(method: String) {
        let object = MCPJSONRPC.notificationObject(method: method)
        _ = try? rpc(object: object)
    }

    /// - Input: `rpc` — готовый объект JSON-RPC запроса.
    /// - Output: тело ответа строкой.
    /// - What: синхронный мост поверх async HTTP через semaphore.
    /// - Dependencies: perform.
    private func rpc(object: JSONValue) throws -> String {
        var outcome: Result<String, Error>?
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            do {
                outcome = .success(try await self.perform(object: object))
            } catch {
                outcome = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        return try outcome!.get()
    }

    /// - Input: `listTools` — нет входов.
    /// - Output: дескрипторы тулов сервера.
    /// - What: initialize + notifications/initialized + tools/list; HTTP — с сессионным id.
    /// - Dependencies: транспорт сессии.
    func listTools() throws -> [MCPToolDescriptor] {
        _ = try rpc(method: "initialize", params: [
            "protocolVersion": "2025-03-26",
            "capabilities": [:],
            "clientInfo": ["name": "myCoder", "version": "2"]
        ])
        notify(method: "notifications/initialized")
        let response = try rpc(method: "tools/list", params: [:])
        return try MCPJSONRPC.tools(serverID: serverID, fromJSON: response)
    }

    /// - Input: `callTool` — оригинальное имя тула и типизированные аргументы.
    /// - Output: текст результата.
    /// - What: tools/call одним запросом, ответ через MCPJSONRPC.callText.
    /// - Dependencies: транспорт сессии.
    func callTool(name: String, arguments: [String: JSONValue]) throws -> String {
        let response = try rpc(method: "tools/call", params: [
            "name": .string(name),
            "arguments": .object(arguments)
        ])
        return try MCPJSONRPC.callText(fromJSON: response)
    }

    /// - Input: `terminate` — нет входов.
    /// - Output: нет.
    /// - What: завершает процесс сервера (stdio) / ничего (HTTP).
    /// - Dependencies: нет.
    func terminate() {}
}

/// Общий живой рантайм: сессии живут между ходами, дескрипторы кэшируются,
/// discovery параллельный с таймаутом на сервер — медленный сервер не
/// блокирует остальные и честно попадает в failures.
/// Всё изменяемое состояние рантайма под одним `Mutex` (книга, п. 4.2).
package final class LiveMCPRuntime: MCPToolCalling, Sendable {
    package static let shared = LiveMCPRuntime()

    private struct State: Sendable {
        /// Таймаут обнаружения MCP-серверов. Node-серверы под нагрузкой (сборка
        /// проекта) стартуют дольше 20 с — прежний порог давал ложные «нет ответа
        /// на initialize», хотя сервер жив (живой отчёт 17.12).
        var discoveryTimeout: TimeInterval = 60
        var sessions: [String: any MCPSession] = [:]
        var descriptorsByQualified: [String: MCPToolDescriptor] = [:]
        var failuresByServer: [String: String] = [:]
    }

    private let state = Mutex(State())

    private init() {}

    /// Таймаут на один сервер при discovery и вызове (секунды).
    package var discoveryTimeout: TimeInterval {
        get { state.withLock { $0.discoveryTimeout } }
        set { state.withLock { $0.discoveryTimeout = newValue } }
    }

    /// Ошибки последнего discovery по серверам (id → причина).
    package var lastFailures: [String: String] {
        state.withLock { $0.failuresByServer }
    }

    /// - Input: `mcpDescriptor` — квалифицированное имя тула.
    /// - Output: дескриптор или nil.
    /// - What: поиск в реестре рантайма.
    /// - Dependencies: реестр дескрипторов.
    package func mcpDescriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor? {
        state.withLock { state in
            state.descriptorsByQualified[qualifiedName]
                ?? state.descriptorsByQualified[MCPToolNaming.sanitize(qualifiedName)]
        }
    }

    /// - Input: `mcpCall` — квалифицированное имя и строковые аргументы.
    /// - Output: текст результата сервера.
    /// - What: выполняет живой MCP-вызов; ошибки сервера — бросок.
    /// - Dependencies: сессия сервера.
    package func mcpCall(qualifiedName: String, arguments: [String: String]) throws -> String {
        guard let descriptor = mcpDescriptor(forQualifiedName: qualifiedName) else {
            throw MCPCallError.notConnected("MCP-тул \(qualifiedName) не подключён: нет дескриптора")
        }
        let session = state.withLock { $0.sessions[descriptor.serverID] }
        guard let session else {
            throw MCPCallError.notConnected("MCP-сервер \(descriptor.serverID) не подключён")
        }
        return try session.callTool(
            name: descriptor.name,
            arguments: MCPArguments.typedObject(from: arguments)
        )
    }

    /// Подключить серверы и собрать дескрипторы. Существующие живые сессии
    /// переиспользуются; недоступные честно уходят в failures.
    /// - Input: `discover` — серверы из mcp.json.
    /// - Output: (тулы, failures по серверам).
    /// - What: параллельное подключение с таймаутом на сервер; живые сессии переиспользуются.
    /// - Dependencies: сессии серверов.
    package func discover(servers: [MCPServerEntry]) async -> (tools: [MCPToolDescriptor], failures: [String: String]) {
        let enabled = servers.filter(\.isEnabled)
        await withTaskGroup(of: Void.self) { group in
            for server in enabled {
                group.addTask { await self.connect(server: server) }
            }
        }
        return snapshotState()
    }

    /// - Input: `snapshotState` — нет входов.
    /// - Output: текущие тулы и ошибки.
    /// - What: снимок реестра под локом.
    /// - Dependencies: нет.
    private func snapshotState() -> (tools: [MCPToolDescriptor], failures: [String: String]) {
        state.withLock { (tools: Array($0.descriptorsByQualified.values), failures: $0.failuresByServer) }
    }

    /// - Input: `registerTools` — дескрипторы сервера и его id.
    /// - Output: нет.
    /// - What: заменяет дескрипторы сервера и снимает его failure.
    /// - Dependencies: нет.
    private func registerTools(_ tools: [MCPToolDescriptor], serverID: String) {
        state.withLock { state in
            state.descriptorsByQualified = state.descriptorsByQualified.filter { $0.value.serverID != serverID }
            for tool in tools { state.descriptorsByQualified[tool.qualifiedName] = tool }
            state.failuresByServer.removeValue(forKey: serverID)
        }
    }

    /// - Input: `registerFailure` — id сервера и сообщение.
    /// - Output: нет.
    /// - What: терминирует сессию, чистит дескрипторы, фиксирует причину.
    /// - Dependencies: нет.
    private func registerFailure(serverID: String, message: String) {
        state.withLock { state in
            state.sessions.removeValue(forKey: serverID)?.terminate()
            state.descriptorsByQualified = state.descriptorsByQualified.filter { $0.value.serverID != serverID }
            state.failuresByServer[serverID] = message
        }
    }

    /// - Input: `connect` — конфиг сервера.
    /// - Output: нет.
    /// - What: создаёт сессию и в таймауте выполняет listTools; регистрирует успех или отказ.
    /// - Dependencies: сессии, withMCPTimeout.
    private func connect(server: MCPServerEntry) async {
        let timeout = discoveryTimeout
        do {
            let session = try session(for: server, timeout: timeout)
            let tools = try await withMCPTimeout(timeout) {
                try await Task.detached { try session.listTools() }.value
            }
            registerTools(tools, serverID: server.id)
        } catch {
            registerFailure(
                serverID: server.id,
                message: (error as? MCPCallError)?.message ?? error.localizedDescription
            )
        }
    }

    /// - Input: `session` — конфиг сервера и таймаут.
    /// - Output: живая сессия.
    /// - What: кэш по serverID; HTTP при url без command, иначе stdio-процесс.
    /// - Dependencies: нет.
    private func session(for server: MCPServerEntry, timeout: TimeInterval) throws -> any MCPSession {
        if let existing = state.withLock({ $0.sessions[server.id] }) {
            return existing
        }
        let created: any MCPSession
        if server.url != nil, server.command == nil || server.command == server.url {
            created = try HTTPMCPSession(server: server, timeout: timeout)
        } else {
            created = try StdioMCPSession(server: server, timeout: timeout)
        }
        state.withLock { $0.sessions[server.id] = created }
        return created
    }

    /// - Input: `withMCPTimeout` — таймаут и операция.
    /// - Output: результат операции.
    /// - What: гонка операции с таймером в task group; проигравший отменяется.
    /// - Dependencies: нет.
    private func withMCPTimeout<T>(_ timeout: TimeInterval,
                                   operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw MCPCallError.timeout("таймаут \(Int(timeout)) с")
            }
            guard let first = try await group.next() else {
                throw MCPCallError.timeout("таймаут \(Int(timeout)) с")
            }
            group.cancelAll()
            return first
        }
    }
}

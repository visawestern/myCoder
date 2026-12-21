import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

import MyCoderCore
import MyCoderStorage

/// Живая сессия одного MCP-сервера (stdio-процесс или HTTP-конец).
package protocol MCPSession: AnyObject, Sendable {
    var serverID: String { get }
    var isAlive: Bool { get }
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
/// Синхронные запросы сериализуются; ответ может получить только текущий запрос.
/// Состояние ответа и очередь чтения изолированы проверяемыми Mutex.
/// Ожидание происходит отдельно, на собственном семафоре с монотонным сроком.
/// Обработка EOF сохраняет последнюю полную строку; явная остановка её отменяет.
package final class StdioMCPSession: MCPSession {
    private struct AwaitedReply {
        let id: Int
        let wakeup: DispatchSemaphore
        var line: String?
    }

    private struct ReplyChannel {
        enum Status { case open, ended, stopped }
        var status = Status.open
        var nextID = 1
        var active: AwaitedReply?
    }

    package let serverID: String
    package var isAlive: Bool { !isClosed && process.isRunning }
    private let initialized = Mutex(false)
    private let process = Process()
    private let inputHandle: FileHandle
    private let outputReader: Mutex<any DispatchSourceRead>
    private let requestLock = Mutex(())
    private let replies = Mutex(ReplyChannel())
    private let buffer = Mutex(Data())
    private let timeout: TimeInterval

    private var isClosed: Bool { replies.withLock { $0.status != .open } }

    private var closedError: MCPCallError {
        .notConnected("канал к \(serverID) закрыт")
    }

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
        let output = outputPipe.fileHandleForReading
        let descriptor = output.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            throw MCPCallError.notConnected("не удаётся читать канал \(server.id)")
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        try process.run()
        self.inputHandle = inputPipe.fileHandleForWriting
        let outputQueue = DispatchQueue(label: "com.mycoder.mcp-stdout")
        self.outputReader = Mutex(DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: outputQueue))
        outputReader.withLock { reader in
            reader.setCancelHandler {
                try? output.close() // best-effort: the reply channel has already been retired.
            }
            reader.setEventHandler { [weak self] in self?.readStdout(descriptor) }
            reader.resume()
        }
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
    }

    deinit { outputReader.withLock { $0.cancel() } }

    /// - Input: stdout's nonblocking descriptor, owned by the serial read source.
    /// - Output: none; delivers all available bytes in order, then the EOF signal.
    /// - What: drains through EOF in the same readiness event, even when final bytes and EOF arrived together.
    /// - Dependencies: read, errno, ingest, receiveEOF.
    private func readStdout(_ descriptor: Int32) {
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        while !outputReader.withLock({ $0.isCancelled }) {
            let count = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                ingest(Data(bytes.prefix(count)))
            } else if count == 0 {
                receiveEOF()
                return
            } else {
                let error = errno
                if error == EINTR { continue }
                if error != EAGAIN, error != EWOULDBLOCK { receiveEOF() }
                return
            }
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
    /// - Dependencies: `Mutex` буфера и канала ответа.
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
            replies.withLock { channel in
                guard channel.status == .open, let reply = channel.active,
                      reply.id == id, reply.line == nil else { return }
                channel.active?.line = line
                reply.wakeup.signal()
            }
        }
    }

    /// - Input: none; stdout was drained before EOF.
    /// - Output: none; the last complete line remains available to its request.
    /// - What: ends the response channel without invalidating a complete reply.
    /// - Dependencies: closeReplyChannel.
    private func receiveEOF() { closeReplyChannel(explicitStop: false) }

    /// - Input: whether the caller explicitly cancelled, rather than observing EOF.
    /// - Output: none; wakes the current request and retires the child once.
    /// - What: explicit cancellation wins even after EOF; no wait under the reply lock.
    /// - Dependencies: replies, outputReader, Process.
    private func closeReplyChannel(explicitStop: Bool) {
        let shouldStop = replies.withLock { channel in
            let wasOpen = channel.status == .open
            guard wasOpen || explicitStop && channel.status == .ended else { return false }
            channel.status = explicitStop ? .stopped : .ended
            if explicitStop { channel.active?.line = nil }
            channel.active?.wakeup.signal()
            return wasOpen
        }
        // A server can close stdout and keep running; only the open → closed
        // transition may stop it, outside the lock and the request wait.
        if shouldStop {
            outputReader.withLock { $0.cancel() }
            if process.isRunning { process.terminate() }
        }
    }

    /// - Input: writeLine — объект JSON-RPC.
    /// - Output: нет.
    /// - What: пишет одну JSON-строку в stdin процесса.
    /// - Dependencies: нет.
    private func writeLine(_ object: JSONValue) throws {
        guard !isClosed else { throw closedError }
        guard let line = MCPJSONRPC.encodeLine(object) else {
            throw MCPCallError.invalidResponse("не сериализуется запрос к \(serverID)")
        }
        let data = Data((line + "\n").utf8)
        do {
            try inputHandle.write(contentsOf: data)
        } catch {
            if isClosed { throw closedError }
            throw MCPCallError.timeout("канал к \(serverID) закрыт: \(error.localizedDescription)")
        }
    }

    /// - Input: `request` — метод и параметры.
    /// - Output: строка JSON-RPC ответа по id.
    /// - What: регистрирует ровно одного получателя до записи; ждёт отдельно от состояния канала.
    /// - Dependencies: replies, requestLock, DispatchSemaphore.
    private func request(method: String, params: [String: JSONValue]) throws -> String {
        try requestLock.withLock { _ in
            let wakeup = DispatchSemaphore(value: 0)
            let id = try replies.withLock { channel in
                guard channel.status == .open else { throw closedError }
                let id = channel.nextID
                channel.nextID += 1
                channel.active = AwaitedReply(id: id, wakeup: wakeup)
                return id
            }
            defer { replies.withLock { $0.active = nil } }
            try writeLine(MCPJSONRPC.requestObject(id: id, method: method, params: params))
            _ = wakeup.wait(timeout: .now() + timeout)
            return try replies.withLock { channel in
                guard channel.status != .stopped else { throw closedError }
                if let response = channel.active?.line { return response }
                guard channel.status == .open else { throw closedError }
                throw MCPCallError.timeout("\(serverID): нет ответа на \(method) за \(Int(timeout)) с")
            }
        }
    }

    /// - Input: `notify` — метод уведомления.
    /// - Output: нет.
    /// - What: пишет уведомление без ожидания ответа.
    /// - Dependencies: нет.
    private func notify(method: String) throws {
        try writeLine(MCPJSONRPC.notificationObject(method: method))
    }

    /// - Input: `handshake` — нет входов.
    /// - Output: нет.
    /// - What: initialize (protocolVersion 2025-03-26, clientInfo myCoder) + notifications/initialized.
    /// - Dependencies: request/notify.
    private func handshake() throws {
        let reply = try request(method: "initialize", params: [
            "protocolVersion": "2025-03-26",
            "capabilities": [:],
            "clientInfo": ["name": "myCoder", "version": "2"]
        ])
        try MCPJSONRPC.validateInitialization(reply)
        try notify(method: "notifications/initialized")
    }

    /// - Input: `listTools` — нет входов.
    /// - Output: дескрипторы тулов сервера.
    /// - What: initialize + notifications/initialized + tools/list; HTTP — с сессионным id.
    /// - Dependencies: транспорт сессии.
    package func listTools() throws -> [MCPToolDescriptor] {
        try initialized.withLock { ready in
            guard !ready else { return }
            try handshake()
            ready = true
        }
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
    /// - What: closes the session and wakes the request before terminating the process.
    /// - Dependencies: closeReplyChannel.
    package func terminate() { closeReplyChannel(explicitStop: true) }
}

/// HTTP MCP (streamable HTTP, напр. context7): POST JSON-RPC, ответ —
/// чистый JSON или SSE-поток; `MCP-Session-Id` сохраняется после
/// initialize и едет во всех последующих запросах.
/// Изменяемое состояние (session-id и счётчик id) под `Mutex` (книга, п. 4.2).
final class HTTPMCPSession: MCPSession {
    struct HTTPFailure: LocalizedError {
        let status: Int
        var errorDescription: String? { "HTTP \(status)" }
    }

    private struct State: Sendable {
        var closed = false
        var sessionID: String?
        var nextID = 1
    }

    let serverID: String
    var isAlive: Bool { state.withLock { !$0.closed } }
    private let initialized = Mutex(false)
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
                if http.statusCode == 404 { terminate() }
                throw HTTPFailure(status: http.statusCode)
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
        return try MCPJSONRPC.extractingPayload(fromHTTPBody: rpc(object: object))
    }

    /// - Input: `notify` — метод уведомления.
    /// - Output: нет.
    /// - What: пишет уведомление без ожидания ответа.
    /// - Dependencies: нет.
    private func notify(method: String) throws {
        let object = MCPJSONRPC.notificationObject(method: method)
        _ = try rpc(object: object)
    }

    /// - Input: `rpc` — готовый объект JSON-RPC запроса.
    /// - Output: тело ответа строкой.
    /// - What: синхронный мост поверх async HTTP через semaphore.
    /// - Dependencies: perform.
    private func rpc(object: JSONValue) throws -> String {
        guard isAlive else { throw MCPCallError.notConnected(serverID) }
        let outcome = Mutex<Result<String, Error>?>(nil)
        let semaphore = DispatchSemaphore(value: 0)
        let task = Task {
            do {
                let response = try await perform(object: object)
                outcome.withLock { $0 = .success(response) }
            } catch {
                outcome.withLock { $0 = .failure(error) }
            }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success,
              let result = outcome.withLock({ $0 }) else {
            task.cancel()
            throw MCPCallError.timeout("\(serverID): timeout")
        }
        return try result.get()
    }

    /// - Input: Current HTTP session and endpoint.
    /// - Output: The server's advertised tool schemas.
    /// - What: Complete initialization once before requesting the catalog.
    /// - Dependencies: MCPJSONRPC and the HTTP transport.
    func listTools() throws -> [MCPToolDescriptor] {
        try initialized.withLock { ready in
            guard !ready else { return }
            let reply = try rpc(method: "initialize", params: [
                "protocolVersion": "2025-03-26",
                "capabilities": [:],
                "clientInfo": ["name": "myCoder", "version": "2"]
            ])
            try MCPJSONRPC.validateInitialization(reply)
            try notify(method: "notifications/initialized")
            ready = true
        }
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
    func terminate() { state.withLock { $0.closed = true } }
}

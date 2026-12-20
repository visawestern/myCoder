import Foundation
import Synchronization
import MyCoderCore
import MyCoderStorage

/// Общий живой рантайм: сессии живут между ходами, дескрипторы кэшируются,
/// discovery параллельный с таймаутом на сервер — медленный сервер не
/// блокирует остальные и честно попадает в failures.
/// Всё изменяемое состояние рантайма под одним `Mutex` (книга, п. 4.2).
/// Один рантайм на `AppEnvironment` (книга, п. 3.4), в наборе
/// `ToolRuntimeServices`.
package final class LiveMCPRuntime: MCPToolCalling, Sendable {

    private struct Connection: Sendable {
        let session: any MCPSession
        let tools: [MCPToolDescriptor]
    }

    private struct Pending: Sendable {
        let id = UUID()
        let task: Task<Connection, Error>
    }

    private struct State: Sendable {
        var configs: [String: MCPServerEntry] = [:]
        var pending: [String: Pending] = [:]
        var freshUntil: [String: ContinuousClock.Instant] = [:]
        /// Таймаут обнаружения MCP-серверов. Node-серверы под нагрузкой (сборка
        /// проекта) стартуют дольше 20 с — прежний порог давал ложные «нет ответа
        /// на initialize», хотя сервер жив (живой отчёт 17.12).
        var discoveryTimeout: TimeInterval = 60
        var sessions: [String: any MCPSession] = [:]
        var descriptorsByQualified: [String: MCPToolDescriptor] = [:]
        var failuresByServer: [String: String] = [:]
    }

    private let state = Mutex(State())

    private let cacheLifetime: Duration

    init(cacheLifetime: Duration = .seconds(60)) {
        self.cacheLifetime = cacheLifetime
    }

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
        try mcpCall(qualifiedName: qualifiedName, nativeArguments: MCPArguments.typedObject(from: arguments))
    }

    /// - Input: qualified tool name and original JSON arguments.
    /// - Output: the server result; execution errors are not retried.
    /// - What: sends the JSON values unchanged to the selected session.
    /// - Dependencies: MCPSession.callTool.
    package func mcpCall(qualifiedName: String, nativeArguments: [String: JSONValue]) throws -> String {
        let match = state.withLock { state -> (MCPToolDescriptor, any MCPSession)? in
            guard let tool = state.descriptorsByQualified[qualifiedName]
                    ?? state.descriptorsByQualified[MCPToolNaming.sanitize(qualifiedName)],
                  let session = state.sessions[tool.serverID] else { return nil }
            return (tool, session)
        }
        guard let (descriptor, session) = match else {
            throw MCPCallError.notConnected("MCP-тул \(qualifiedName) не подключён")
        }
        do {
            return try session.callTool(name: descriptor.name, arguments: nativeArguments)
        } catch {
            // Не повторяем действие: сервер мог исполнить его до обрыва.
            state.withLock { state in
                if state.sessions[descriptor.serverID] === session {
                    state.freshUntil.removeValue(forKey: descriptor.serverID)
                }
            }
            throw error
        }
    }

    /// - Input: текущий снимок конфигурации MCP.
    /// - Output: доступные схемы и ошибки только включённых серверов.
    /// - What: повторные и параллельные ходы разделяют поиск. Смена настроек
    ///   сразу отменяет устаревший результат, в том числе при пустом списке.
    /// - Dependencies: connect, publish, ContinuousClock.
    package func discover(servers: [MCPServerEntry]) async -> (tools: [MCPToolDescriptor], failures: [String: String]) {
        let enabled = Dictionary(servers.filter(\.isEnabled).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var retired: [any MCPSession] = []
        let work = state.withLock { state -> [String: Pending] in
            let removed = Set(state.configs.keys.filter { state.configs[$0] != enabled[$0] })
            for id in removed {
                state.pending.removeValue(forKey: id)?.task.cancel()
                if let session = state.sessions.removeValue(forKey: id) { retired.append(session) }
                state.freshUntil.removeValue(forKey: id)
                state.failuresByServer.removeValue(forKey: id)
            }
            state.descriptorsByQualified = state.descriptorsByQualified.filter { !removed.contains($0.value.serverID) }
            state.configs = enabled
            let timeout = state.discoveryTimeout
            for (id, config) in enabled where state.pending[id] == nil {
                let existing = state.sessions[id]
                let live = existing?.isAlive == true ? existing : nil
                if live != nil, let expiry = state.freshUntil[id], expiry > .now { continue }
                state.pending[id] = Pending(task: Task.detached {
                    try await Self.connect(server: config, existing: live, timeout: timeout)
                })
            }
            return state.pending
        }
        for session in retired { session.terminate() }
        for (id, pending) in work {
            let result = await pending.task.result
            publish(result, id: id, token: pending.id)
        }
        return state.withLock { state in
            let ids = Set(enabled.keys.filter { state.configs[$0] == enabled[$0] })
            return (state.descriptorsByQualified.values.filter { ids.contains($0.serverID) },
                    state.failuresByServer.filter { ids.contains($0.key) })
        }
    }

    /// - Input: результат, id сервера и идентификатор общей попытки.
    /// - Output: нет.
    /// - What: публикует ровно один раз, не возвращает удалённый сервер.
    /// - Dependencies: Mutex, MCPSession.
    private func publish(_ result: Result<Connection, Error>, id: String, token: UUID) {
        let retired: (any MCPSession)? = state.withLock { state in
            guard state.pending[id]?.id == token else {
                if case .success(let connection) = result, state.sessions[id] !== connection.session {
                    return connection.session
                }
                return nil
            }
            state.pending.removeValue(forKey: id)
            state.descriptorsByQualified = state.descriptorsByQualified.filter { $0.value.serverID != id }
            switch result {
            case .success(let connection):
                state.sessions[id] = connection.session
                state.freshUntil[id] = ContinuousClock.now.advanced(by: cacheLifetime)
                for tool in connection.tools { state.descriptorsByQualified[tool.qualifiedName] = tool }
                state.failuresByServer.removeValue(forKey: id)
                return nil
            case .failure(let error):
                // These reasons also enter the model prompt. Never forward a server body or URL.
                switch error {
                case let http as HTTPMCPSession.HTTPFailure: state.failuresByServer[id] = "HTTP \(http.status)"
                case MCPCallError.timeout: state.failuresByServer[id] = "timeout"
                default: state.failuresByServer[id] = "discovery failed"
                }
                state.freshUntil.removeValue(forKey: id)
                return state.sessions.removeValue(forKey: id)
            }
        }
        retired?.terminate()
    }

    /// - Input: конфигурация, живая сессия при обновлении и таймаут.
    /// - Output: одно подключение со схемами.
    /// - What: создаёт транспорт только при отсутствии пригодного соединения.
    /// - Dependencies: HTTPMCPSession, StdioMCPSession, withMCPTimeout.
    private static func connect(server: MCPServerEntry, existing: (any MCPSession)?,
                                timeout: TimeInterval) async throws -> Connection {
        try Task.checkCancellation()
        let session: any MCPSession
        if let existing {
            session = existing
        } else if server.url != nil, server.command == nil || server.command == server.url {
            session = try HTTPMCPSession(server: server, timeout: timeout)
        } else {
            session = try StdioMCPSession(server: server, timeout: timeout)
        }
        do {
            let tools = try await withMCPTimeout(timeout) {
                try session.listTools()
            }
            try Task.checkCancellation()
            return Connection(session: session, tools: tools)
        } catch {
            if existing == nil { session.terminate() }
            throw error
        }
    }

    /// - Input: `withMCPTimeout` — таймаут и операция.
    /// - Output: результат операции.
    /// - What: гонка операции с таймером в task group; проигравший отменяется.
    /// - Dependencies: нет.
    private static func withMCPTimeout<T: Sendable>(_ timeout: TimeInterval,
                                   operation: @escaping @Sendable () throws -> T) async throws -> T {
        // A task group waits for blocking stdio reads even after cancellation.
        // Deliver only the first result and let connect terminate an overdue session.
        let (stream, reply) = AsyncStream<Result<T, Error>>.makeStream()
        DispatchQueue.global(qos: .userInitiated).async {
            reply.yield(Result { try operation() })
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(timeout))
            reply.yield(.failure(MCPCallError.timeout("timeout")))
        }
        defer {
            deadline.cancel()
            reply.finish()
        }
        for await result in stream { return try result.get() }
        throw CancellationError()
    }
}

import Foundation
import Network
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `SubagentRunner`: заголовки (`title(for:)` — обрезка 60,
/// переводы строк, пусто → "Sub-agent"), read-only gate (`isReadOnly` —
/// канонические имена, алиасы, мутации), `roleName`, и главное — `launch`:
/// unsupported-транспорт (быстрый error + persist + status done), мёртвый
/// openAI-эндпоинт (throw → catch → status failed), и ПОЛНЫЙ tool-loop с
/// НАСТОЯЩИМ фейковым OpenAI-сервером (NWListener на свободном порту с
/// scripted-ответами): read-only вызов исполняется, мутация → «denied»,
/// итерации и персист сообщений в дочернюю сессию.
///
/// Сессия/сообщения — изолированная тестовая БД (SwiftPM-домен).
@MainActor
@Suite("SubagentRunner — подагент в дочерней сессии", .serialized)
struct SubagentRunnerTests {

    // MARK: - Fake OpenAI server (in-process)

    private final class FakeModelServer: @unchecked Sendable {
        private var listener: NWListener?
        private let responses: [String]
        private let semaphore = DispatchSemaphore(value: 0)
        private var actualPort: Int = 0
        private(set) var requestCount = 0
        private let lock = NSLock()

        init(responses: [String]) { self.responses = responses }

        func start() throws {
            let listener = try NWListener(using: .tcp)
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state, let port = listener.port {
                    self?.actualPort = Int(port.rawValue)
                    self?.semaphore.signal()
                }
                if case .failed = state { self?.semaphore.signal() }
            }
            listener.start(queue: .global())
            self.listener = listener
            guard semaphore.wait(timeout: .now() + 5) == .success, actualPort > 0 else {
                throw CancellationError()
            }
        }

        private func handle(_ connection: NWConnection) {
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, _, _ in
                guard let self, let data, !data.isEmpty else {
                    connection.cancel(); return
                }
                lock.lock()
                let index = min(requestCount, responses.count - 1)
                requestCount += 1
                let content = responses[max(0, index)]
                lock.unlock()

                let object: [String: Any] = [
                    "choices": [["message": ["role": "assistant", "content": content]]]
                ]
                let jsonData = (try? JSONSerialization.data(withJSONObject: object))
                    ?? Data(#"{"choices":[{"message":{"content":"error"}}]}"#.utf8)
                let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(jsonData.count)\r\n\r\n"
                    + String(decoding: jsonData, as: UTF8.self)
                // Не блокируем global-поток семафором внутри receive-callback'а:
                // под нагрузкой полного прогона это исчерпывает пул потоков.
                connection.send(content: response.data(using: .utf8),
                                completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        func stop() { listener?.cancel() }

        var baseURL: String { "http://127.0.0.1:\(actualPort)/v1" }
    }

    private func tempProjectRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-subagent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "func hello() -> String { \"hi\" }\n"
            .write(to: root.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
        return root
    }

    private func context(transport: SubagentRunner.Transport, projectRoot: URL) -> SubagentRunner.Context {
        SubagentRunner.Context(
            parentSessionID: "parent-\(UUID().uuidString)",
            projectKey: ChatSession.standaloneProjectKey,
            directory: projectRoot.path,
            projectRoot: projectRoot.path,
            transport: transport)
    }

    /// Дочерняя сессия по родителю (правильный API для сабагента).
    private func childSession(parentID: String) -> ChatSession? {
        DatabaseBridge.shared.loadChildSessions(
            parentID: parentID, projectKey: ChatSession.standaloneProjectKey).first
    }

    // MARK: - pure helpers

    @Test("title: обрезка до 60 символов, переводы строк, пусто → Sub-agent")
    func titleRules() {
        #expect(SubagentRunner.title(for: "") == "Sub-agent")
        #expect(SubagentRunner.title(for: "   ") == "Sub-agent")
        #expect(SubagentRunner.title(for: "перенос\nстрок") == "перенос строк")
        let long = String(repeating: "я", count: 80)
        let title = SubagentRunner.title(for: long)
        #expect(title.count == 60)
        #expect(title.hasSuffix("…"))
        let exactly = String(repeating: "z", count: 60)
        #expect(SubagentRunner.title(for: exactly) == exactly)
    }

    @Test("isReadOnly: канонические read-only, алиасы, мутации")
    func readOnlyGate() {
        #expect(SubagentRunner.isReadOnly(WebToolCall(name: "read_file", arguments: [:])))
        #expect(SubagentRunner.isReadOnly(WebToolCall(name: "list_dir", arguments: [:])))
        #expect(SubagentRunner.isReadOnly(WebToolCall(name: "grep", arguments: [:])))
        // Алиасы канонизируются перед проверкой (LS → list_dir).
        #expect(SubagentRunner.isReadOnly(WebToolCall(name: "LS", arguments: [:])))
        // Мутации — не read-only.
        #expect(!SubagentRunner.isReadOnly(WebToolCall(name: "write_file", arguments: [:])))
        #expect(!SubagentRunner.isReadOnly(WebToolCall(name: "run_command", arguments: [:])))
        #expect(!SubagentRunner.isReadOnly(WebToolCall(name: "unknown_tool", arguments: [:])))
    }

    @Test("roleName: три роли")
    func roleNames() {
        #expect(SubagentRunner.roleName(.user) == "user")
        #expect(SubagentRunner.roleName(.assistant) == "assistant")
        #expect(SubagentRunner.roleName(.system) == "system")
    }

    // MARK: - launch: unsupported / dead endpoint

    @Test("launch: unsupported транспорт — быстрый error + persist + status done")
    func launchUnsupported() async throws {
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let description = "Подагент-разведчик"

        let ctx = context(
            transport: .unsupported(reason: "провайдер не поддерживает OpenAI-совместимый API"),
            projectRoot: project)
        let result = await SubagentRunner.launch(
            description: description, prompt: "найди файлы", context: ctx)

        #expect(result == "error: провайдер не поддерживает OpenAI-совместимый API")

        // Дочерняя сессия создана и помечена done (не failed: ответ — не throw).
        let child = try #require(childSession(parentID: ctx.parentSessionID))
        #expect(child.subagentStatus == SubagentRunner.statusDone)
        // Промпт и ответ модели персистятся.
        let messages = DatabaseBridge.shared.loadMessages(sessionId: child.id)
        #expect(messages.contains { $0.role == .user && $0.content == "найди файлы" })
        #expect(messages.contains { $0.role == .assistant })
    }

    @Test("launch: мёртвый openAI-эндпоинт — throw → catch → status failed")
    func launchDeadEndpoint() async throws {
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let description = "Подагент-недоступный"

        // Порт 1 — соединение отвергается мгновенно.
        let ctx = context(
            transport: .openAICompatible(
                baseURL: URL(string: "http://127.0.0.1:1/v1")!, apiKey: "k", model: "m"),
            projectRoot: project)
        let result = await SubagentRunner.launch(
            description: description, prompt: "ping", context: ctx)

        #expect(result.hasPrefix("error:"))
        let child = try #require(childSession(parentID: ctx.parentSessionID))
        #expect(child.subagentStatus == SubagentRunner.statusFailed)
    }

    // MARK: - launch: полный tool-loop с фейковым сервером

    @Test("launch: read-only tool-call исполняется, затем финальный ответ")
    func launchToolLoopReadOnly() async throws {
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let description = "Подагент-читатель"
        let server = FakeModelServer(responses: [
            #"""
```tool
{"name": "read_file", "args": {"path": "App.swift"}}
```
"""#,
            "Файл содержит функцию hello."
        ])
        try server.start()
        defer { server.stop() }

        let ctx = context(
            transport: .openAICompatible(
                baseURL: URL(string: server.baseURL)!, apiKey: "k", model: "m"),
            projectRoot: project)
        let result = await SubagentRunner.launch(
            description: description, prompt: "прочитай App.swift", context: ctx)

        #expect(result == "Файл содержит функцию hello.")
        #expect(server.requestCount == 2, "две итерации: вызов тула + финал")

        let child = try #require(childSession(parentID: ctx.parentSessionID))
        #expect(child.subagentStatus == SubagentRunner.statusDone)
        let messages = DatabaseBridge.shared.loadMessages(sessionId: child.id)
        // Промпт + оба ответа модели персистятся (1 user + 2 assistant).
        #expect(messages.filter { $0.role == .user }.count == 1)
        #expect(messages.filter { $0.role == .assistant }.count == 2)
    }

    @Test("launch: мутирующий tool-call — denied, ветвление без исполнения")
    func launchToolLoopDenied() async throws {
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let description = "Подагент-мутатор"
        let server = FakeModelServer(responses: [
            #"""
```tool
{"name": "write_file", "args": {"path": "hack.swift", "content": "x"}}
```
"""#,
            "Не могу менять файлы из подагента."
        ])
        try server.start()
        defer { server.stop() }

        let ctx = context(
            transport: .openAICompatible(
                baseURL: URL(string: server.baseURL)!, apiKey: "k", model: "m"),
            projectRoot: project)
        let result = await SubagentRunner.launch(
            description: description, prompt: "создай файл", context: ctx)

        #expect(result == "Не могу менять файлы из подагента.")
        // Мутация НЕ исполнена: файла на диске нет.
        #expect(FileManager.default.fileExists(
            atPath: project.appendingPathComponent("hack.swift").path) == false)
        // Ветка denied прошла — обе итерации совершились.
        #expect(server.requestCount == 2)
    }
}
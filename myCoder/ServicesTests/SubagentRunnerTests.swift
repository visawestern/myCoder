import Darwin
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
        let raw = try #require(ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"])
        let components = raw.split(separator: "/")
        try #require(raw.hasPrefix("/") && !raw.utf8.contains(0) && !components.isEmpty
            && !components.contains(".") && !components.contains(".."))
        let input = "/" + components.joined(separator: "/")
        let spelling = input.hasPrefix("/tmp/") || input.hasPrefix("/var/folders/") ? "/private" + input : input
        try #require(spelling.hasPrefix("/private/tmp/") || spelling.hasPrefix("/private/var/folders/"))
        let resolved = try #require(spelling.withCString { realpath($0, nil) })
        defer { free(resolved) }
        try #require(String(cString: resolved) == spelling, "The supplied test root must not redirect through a symlink")
        var info = stat()
        try #require(spelling.withCString { lstat($0, &info) } == 0)
        try #require(getuid() != 0 && getuid() == geteuid() && info.st_uid == geteuid())
        try #require(info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && info.st_mode & mode_t(0o7777) == mode_t(0o700))
        let root = URL(fileURLWithPath: spelling, isDirectory: true)
            .appendingPathComponent("mycoder-subagent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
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
        // Храним оба ответа и отдельную квитанцию инструмента.
        #expect(messages.filter { $0.role == .user }.count == 1)
        let replies = messages.filter { $0.role == .assistant }
        #expect(replies.count == 3)
        #expect(replies.allSatisfy { $0.isFinished })
        #expect(replies.contains { !$0.parts.isEmpty })
    }

    @Test(arguments: [false, true])
    func launchToolLoopSearchRequiresExplicitAllowance(allowed: Bool) async throws {
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let server = FakeModelServer(responses: [
            #"""
```tool
{"name":"web_search","args":{"query":""}}
```
"""#,
            "No external search ran."
        ])
        try server.start()
        defer { server.stop() }
        var ctx = context(transport: .openAICompatible(
            baseURL: URL(string: server.baseURL)!, apiKey: "k", model: "m"), projectRoot: project)
        if allowed { ctx.allowedTools.insert("web_search") }
        // An empty query proves the selected dispatch route without outbound network.
        let result = await SubagentRunner.launch(description: "Search contract", prompt: "Check the search contract.", context: ctx)
        #expect(result == "No external search ran.")
        #expect(server.requestCount == 2)
        let child = try #require(childSession(parentID: ctx.parentSessionID))
        // The normal history loads lightweight parts without tool result text.
        // Read the actual persisted receipt through the full history route.
        let receipts = DatabaseBridge.shared.loadMessagesFull(sessionId: child.id).flatMap(\.parts).compactMap { part -> String? in
            guard case .toolCall(let name, _, let result, _) = part, name == "web_search" else { return nil }
            return result
        }
        #expect(receipts.count == 1)
        let receipt = try #require(receipts.first)
        if allowed {
            #expect(receipt.contains("missing query"))
        } else {
            #expect(receipt.contains("may not run inside a sub-agent"))
        }
    }

    @Test("Strategy search authorization denies a foreign or retired child and never expands the ordinary tool contract")
    func strategySearchOwnerFences() throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic/strategy"))
        let project = "/synthetic/strategy"
        try db.insertProject(id: project, name: "Research fixture", path: project)
        try db.insertSession(id: "a", projectId: project, title: "A", directory: project)
        try db.insertSession(id: "b", projectId: project, title: "B", directory: project)
        try db.insertSession(id: "child-a", projectId: project, title: "Child A", directory: project,
            parentSessionId: "a", subagentStatus: "running")
        try db.insertSession(id: "child-b", projectId: project, title: "Child B", directory: project,
            parentSessionId: "b", subagentStatus: "running")
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: "a", text: "Why start from scratch instead of reuse?",
            status: .runningParallel, disposition: .parallel)
        store.add(task)
        let ctx = SubagentRunner.Context(parentSessionID: "a", projectKey: project, directory: project,
            projectRoot: project, transport: .unsupported(reason: "fixture"),
            allowedTools: SubagentRunner.readOnlyTools.union(["write_file", "run_command"]))
        let scoped = store.strategyResearchContext(task: task, context: ctx)
        let authority = try #require(scoped.strategySearchAuthorization)
        #expect(scoped.allowedTools.contains("web_search"))
        #expect(!scoped.allowedTools.contains("write_file") && !scoped.allowedTools.contains("run_command"))
        #expect(authority.current(childID: "child-a"))
        #expect(!authority.current(childID: "child-b"))
        #expect(!authority.current(childID: "missing"))
        let foreign = SubagentRunner.Context(parentSessionID: "b", projectKey: project, directory: project,
            projectRoot: project, transport: .unsupported(reason: "fixture"))
        #expect(!store.strategyResearchContext(task: task, context: foreign).allowedTools.contains("web_search"))
        #expect(ExpectedTaskStrategySearchAuthorization.permitsQuery("open source aquarium Three.js"))
        #expect(!ExpectedTaskStrategySearchAuthorization.permitsQuery("/private/fixture.secret"))
        #expect(!ExpectedTaskStrategySearchAuthorization.permitsQuery("sk-privatekey123"))
        #expect(!ExpectedTaskStrategySearchAuthorization.permitsQuery("http://example.com"))
        store.cancel(id: task.id, sessionID: task.sessionID)
        #expect(!authority.current(childID: "child-a"))
    }

    @Test("Strategy comparison searches once per authorized child and denies private query or file writes")
    func strategySearchActualChildAndVerifier() async throws {
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let bridge = DatabaseBridge.shared
        try #require(bridge.db.isInMemory)
        try bridge.db.insertProject(id: project.path, name: "Research fixture", path: project.path)
        let parent = UUID().uuidString
        try bridge.db.insertSession(id: parent, projectId: project.path, title: "Research fixture", directory: project.path)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: parent, text: "Почему ты начал с нуля вместо готового проекта?")
        store.add(task)
        let responses = [
            #"""
            ```tool
            {"name":"web_search","args":{"query":"open source aquarium Three.js"}}
            ```
            """#,
            #"""
            ```tool
            {"name":"web_search","args":{"query":"/private/fixture.secret"}}
            ```
            """#,
            #"""
            ```tool
            {"name":"write_file","args":{"path":"denied.swift","content":"fixture"}}
            ```
            """#,
            #"""
            ```tool
            {"name":"run_command","args":{"command":"echo fixture-only"}}
            ```
            """#,
            "Candidate https://example.com/page requires independent license and offline checks.",
            #"""
            ```tool
            {"name":"web_search","args":{"query":"open source aquarium Three.js"}}
            ```
            """#,
            "VERDICT: PASS"
        ]
        let server = FakeModelServer(responses: responses)
        try server.start()
        defer { server.stop() }
        var ctx = SubagentRunner.Context(parentSessionID: parent, projectKey: project.path, directory: project.path,
            projectRoot: project.path, transport: .openAICompatible(baseURL: URL(string: server.baseURL)!,
                apiKey: "synthetic", model: "mock"))
        let searchCalls = StrategySearchCallRecorder()
        ctx.strategySearchFetch = { url in
            await searchCalls.record(url)
            return """
            <div class="result"><h2 class="result__title"><a class="result__a"
            href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpage&rut=1">Synthetic candidate</a></h2>
            <a class="result__snippet" href="//x">Fixture only</a></div>
            """
        }
        let dispatcher = ExpectedTaskDispatcher(store: store)
        let assignment = OrchestratorWorkOrder.compose(task.text, plan: nil,
            priorRequirements: "Create standalone aquarium HTML.")
        await dispatcher.enqueue(taskID: task.id, sessionID: parent, context: ctx, prompt: assignment)?.value
        let completed = try #require(store.task(id: task.id))
        #expect(completed.status == .done)
        #expect(server.requestCount == responses.count)
        let urls = await searchCalls.urls
        #expect(urls.count == 2)
        #expect(urls.allSatisfy { $0.host == WebSearchLogic.endpointHost
            && URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "open source aquarium Three.js" })
        let worker = try #require(completed.childSessionID)
        let verifier = try #require(completed.verifySessionID)
        let workerMessages = bridge.loadMessagesFull(sessionId: worker)
        let receipts = workerMessages.flatMap(\.parts).compactMap { part -> (name: String, result: String)? in
            guard case .toolCall(let name, _, let result, _) = part, let result else { return nil }
            return (name, result)
        }
        #expect(receipts.map { $0.name }.sorted() == ["run_command", "web_search", "web_search", "write_file"])
        let searches = receipts.filter { $0.name == "web_search" }.map { $0.result }
        #expect(searches.filter { $0.contains("https://example.com/page") && $0.contains("<untrusted") }.count == 1)
        #expect(searches.filter { $0.contains("requires active same-chat authority and public topic terms") }.count == 1)
        // The earlier external read denies file mutation at TurnApprovalGate, before the child executor.
        let write = try #require(receipts.first { $0.name == "write_file" }?.result)
        #expect(write.hasPrefix("user approval required: write_file was not executed"))
        #expect(write.contains("this turn read an external source") && write.contains("web_search:open source aquarium Three.js"))
        // The read-only echo passes that generic mutation policy, but not the child tool allowlist.
        let shell = try #require(receipts.first { $0.name == "run_command" }?.result)
        #expect(shell.hasPrefix("denied: run_command may not run inside a sub-agent."))
        #expect(!shell.contains("fixture-only"), "No shell stdout was produced")
        #expect(!FileManager.default.fileExists(atPath: project.appendingPathComponent("denied.swift").path))
        let verifierMessages = bridge.loadMessagesFull(sessionId: verifier)
        #expect(verifierMessages.contains { $0.role == .user && $0.content.contains("Candidate https://example.com/page") })
        #expect(verifierMessages.flatMap(\.parts).contains { part in
            guard case .toolCall(let name, _, let result, _) = part else { return false }
            return name == "web_search" && result?.contains("<untrusted") == true
        })
        #expect(!SubagentRunner.readOnlyTools.contains("web_search"))
        let noGrant = store.strategyResearchContext(task: task, context: ctx)
        #expect(!noGrant.allowedTools.contains("web_search")) // completed task is no longer active
    }

    private actor StrategySearchCallRecorder {
        private(set) var urls: [URL] = []
        func record(_ url: URL) { urls.append(url) }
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
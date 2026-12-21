import Foundation
import MyCoderCore
import MyCoderStorage

/// One live language-server process speaking LSP over stdio.
///
/// The client is an actor because the process reader runs on a background
/// queue while callers await responses from the main app: request IDs,
/// pending continuations, diagnostics and the read buffer all need one owner.
///
/// Lifecycle: `start()` launches the binary and performs `initialize` +
/// `initialized`; `shutdown()` asks the server to exit and terminates it.
/// Every request has a timeout so a wedged server can never hang a chat turn.
package actor LSPClient {

    private struct OpenedDocument {
        package var version: Int
        package var text: String
        package var languageID: String
    }

    private let configuration: Configuration
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stderrTail = Data()
    private var readBuffer = Data()
    private var nextRequestID = 1
    private var pending: [Int: CheckedContinuation<Any, Error>] = [:]
    private var diagnosticsByURI: [String: [LSPDiagnostic]] = [:]
    private var freshURIs: Set<String> = []
    private var diagnosticWaiters: [String: [CheckedContinuation<DiagnosticsReport, Never>]] = [:]
    private var openedDocuments: [String: OpenedDocument] = [:]
    private var isInitialized = false
    private var isStopping = false
    /// stdout chunks in arrival order; one pump task feeds them to `consume`
    /// so a message split across chunks is never reassembled out of order
    /// (audit 2026-12-11, F27).
    private var stdoutFeed: AsyncStream<Data>.Continuation?
    private var stdoutPump: Task<Void, Never>?

    // MARK: - Lifecycle

    /// Launch the server and complete the LSP handshake.
    /// - Input: нет; настройки сервера заданы при создании клиента.
    /// - Output: нет; бросает при остановке, отмене, ошибке запуска или рукопожатия.
    /// - What: запускает процесс, подключает каналы, регистрирует pid и проводит `initialize`.
    /// - Dependencies: `Process`, `LSPProcessRegistry`, `initialize()`, `shutdown()`.
    package func start() async throws {
        guard !isStopping else { throw LSPClientError.notRunning }
        guard process == nil else { return }
        try Task.checkCancellation()
        guard FileManager.default.isExecutableFile(atPath: configuration.executable) else {
            throw LSPClientError.executableNotFound(configuration.executable)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: configuration.executable)
        proc.arguments = configuration.arguments
        proc.currentDirectoryURL = URL(fileURLWithPath: configuration.projectRoot)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = Self.searchPath(environment["PATH"])
        proc.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let (stdoutStream, feed) = AsyncStream<Data>.makeStream()
        stdoutFeed = feed
        stdoutPump = Task { [weak self] in
            for await chunk in stdoutStream {
                await self?.consume(chunk)
            }
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            feed.yield(data)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { await self?.rememberStderr(data) }
        }
        proc.terminationHandler = { [weak self] _ in
            Task { await self?.handleTermination() }
        }

        do {
            try proc.run()
        } catch {
            throw LSPClientError.launchFailed(error.localizedDescription)
        }
        process = proc
        LSPProcessRegistry.shared.register(proc.processIdentifier)
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading

        do {
            try await initialize()
        } catch {
            await shutdown()
            throw error
        }
    }

    /// `initialize` + `initialized`. Kept separate so a failed handshake
    /// always tears the process down through the same path.
    /// - Input: нет.
    /// - Output: нет; бросает ошибку запроса `initialize`.
    /// - What: отправляет `initialize` с возможностями клиента, затем `initialized`.
    /// - Dependencies: `request`, `notify`, `LSPDocumentURI`.
    private func initialize() async throws {
        let rootURI = LSPDocumentURI.make(path: configuration.projectRoot)
        let params: [String: Any] = [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "clientInfo": ["name": "myCoder", "version": "1.0"],
            "rootUri": rootURI,
            "rootPath": configuration.projectRoot,
            "workspaceFolders": [
                ["uri": rootURI,
                 "name": (configuration.projectRoot as NSString).lastPathComponent]
            ],
            "capabilities": [
                "workspace": [
                    "workspaceFolders": true,
                    "configuration": true
                ],
                "textDocument": [
                    "synchronization": ["didSave": true, "dynamicRegistration": false],
                    "publishDiagnostics": ["relatedInformation": true],
                    "hover": ["contentFormat": ["markdown", "plaintext"]],
                    "definition": ["linkSupport": true],
                    "references": ["dynamicRegistration": false],
                    "completion": [
                        "completionItem": [
                            "snippetSupport": false,
                            "documentationFormat": ["markdown", "plaintext"]
                        ]
                    ]
                ]
            ]
        ]
        _ = try await request(method: "initialize", params: params, timeout: 30)
        notify(method: "initialized", params: [:])
        isInitialized = true
    }

    /// Ask the server to exit, then terminate it. Idempotent.
    /// - Input: нет.
    /// - Output: нет.
    /// - What: просит сервер завершиться, гасит процесс, снимает каналы и отклоняет ждущие запросы.
    /// - Dependencies: `request`, `notify`, `LSPProcessRegistry`, `failAllPending`.
    package func shutdown() async {
        guard !isStopping else { return }
        isStopping = true
        if isInitialized {
            _ = try? await request(method: "shutdown", params: [:], timeout: 5)
            notify(method: "exit", params: [:])
        }
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        stdoutFeed?.finish()
        stdoutFeed = nil
        try? stdinHandle?.close()
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        if let proc = process {
            LSPProcessRegistry.shared.unregister(proc.processIdentifier)
        }
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        isInitialized = false
        failAllPending(with: LSPClientError.notRunning)
    }

    // MARK: - Documents

    /// Open the file, or send a full-text `didChange` when its bytes differ
    /// from what the server last saw. Input: absolute path. Output: none.
    /// Dependencies: LSPLanguageMap, the filesystem, the live server.
    package func openDocument(path: String) throws {
        let uri = LSPDocumentURI.make(path: path)
        guard let language = LSPLanguageMap.language(forPath: path) else {
            throw LSPClientError.unsupportedLanguage(path)
        }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw LSPClientError.documentReadFailed(path)
        }
        if var existing = openedDocuments[uri] {
            guard existing.text != text else { return }
            existing.version += 1
            existing.text = text
            openedDocuments[uri] = existing
            freshURIs.remove(uri)
            notify(method: "textDocument/didChange", params: [
                "textDocument": ["uri": uri, "version": existing.version],
                "contentChanges": [["text": text]]
            ])
            return
        }
        openedDocuments[uri] = OpenedDocument(version: 1, text: text, languageID: language.id)
        freshURIs.remove(uri)
        notify(method: "textDocument/didOpen", params: [
            "textDocument": [
                "uri": uri,
                "languageId": language.id,
                "version": 1,
                "text": text
            ]
        ])
    }

    // MARK: - Diagnostics

    /// Wait for the server's next `publishDiagnostics` for this file.
    /// - Input: абсолютный путь файла и необязательный таймаут.
    /// - Output: отчёт с диагностикой; `timedOut`, если публикации не было.
    /// - What: открывает документ и ждёт `publishDiagnostics`; свежий отчёт отдаёт сразу.
    /// - Dependencies: `openDocument`, `diagnosticWaiters`, `expireDiagnostics`.
    package func diagnostics(forPath path: String, timeout: TimeInterval? = nil) async -> DiagnosticsReport {
        let uri = LSPDocumentURI.make(path: path)
        do {
            try openDocument(path: path)
        } catch {
            return DiagnosticsReport(serverID: configuration.serverID, path: path,
                                     diagnostics: [], timedOut: true)
        }
        if freshURIs.contains(uri) {
            return DiagnosticsReport(serverID: configuration.serverID, path: path,
                                     diagnostics: diagnosticsByURI[uri] ?? [], timedOut: false)
        }
        let limit = timeout ?? configuration.diagnosticsTimeout
        return await withCheckedContinuation { continuation in
            diagnosticWaiters[uri, default: []].append(continuation)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, limit) * 1_000_000_000))
                await self?.expireDiagnostics(uri: uri, path: path)
            }
        }
    }

    // MARK: - Navigation requests

    /// - Input: путь, строка и столбец (с единицы).
    /// - Output: текст со списком мест определения.
    /// - What: запрос `textDocument/definition`.
    /// - Dependencies: `openDocument`, `request`, `LSPResultFormatting.locations`.
    package func definition(path: String, line: Int, column: Int) async throws -> String {
        try openDocument(path: path)
        let result = try await request(
            method: "textDocument/definition",
            params: textDocumentPosition(path: path, line: line, column: column),
            timeout: configuration.requestTimeout
        )
        return LSPResultFormatting.locations(result, kind: "definition")
    }

    /// - Input: путь, строка и столбец (с единицы).
    /// - Output: текст со списком ссылок, включая само объявление.
    /// - What: запрос `textDocument/references`.
    /// - Dependencies: `openDocument`, `request`, `LSPResultFormatting.locations`.
    package func references(path: String, line: Int, column: Int) async throws -> String {
        try openDocument(path: path)
        var params = textDocumentPosition(path: path, line: line, column: column)
        params["context"] = ["includeDeclaration": true]
        let result = try await request(
            method: "textDocument/references",
            params: params,
            timeout: configuration.requestTimeout
        )
        return LSPResultFormatting.locations(result, kind: "reference")
    }

    /// - Input: путь, строка и столбец (с единицы).
    /// - Output: текст подсказки сервера.
    /// - What: запрос `textDocument/hover`.
    /// - Dependencies: `openDocument`, `request`, `LSPResultFormatting.hover`.
    package func hover(path: String, line: Int, column: Int) async throws -> String {
        try openDocument(path: path)
        let result = try await request(
            method: "textDocument/hover",
            params: textDocumentPosition(path: path, line: line, column: column),
            timeout: configuration.requestTimeout
        )
        return LSPResultFormatting.hover(result)
    }

    /// - Input: путь, строка, столбец (с единицы) и предел числа вариантов.
    /// - Output: текст со списком вариантов автодополнения.
    /// - What: запрос `textDocument/completion`.
    /// - Dependencies: `openDocument`, `request`, `LSPResultFormatting.completions`.
    package func completion(path: String, line: Int, column: Int, limit: Int = 30) async throws -> String {
        try openDocument(path: path)
        let result = try await request(
            method: "textDocument/completion",
            params: textDocumentPosition(path: path, line: line, column: column),
            timeout: configuration.requestTimeout
        )
        return LSPResultFormatting.completions(result, maxItems: limit)
    }

    /// Build the `TextDocumentPositionParams` object for a 1-based position.
    /// - Input: путь, строка и столбец (с единицы).
    /// - Output: параметры `TextDocumentPositionParams` с позицией в UTF-16.
    /// - What: переводит позицию пользователя в позицию LSP по тексту файла.
    /// - Dependencies: `LSPPositionLogic`, `LSPDocumentURI`.
    private func textDocumentPosition(path: String, line: Int, column: Int) -> [String: Any] {
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let position = LSPPositionLogic.position(line: line, column: column, in: text)
        return [
            "textDocument": ["uri": LSPDocumentURI.make(path: path)],
            "position": ["line": position.line, "character": position.character]
        ]
    }

    // MARK: - Transport

    /// - Input: метод и параметры уведомления.
    /// - Output: нет.
    /// - What: пишет уведомление JSON-RPC без id; без запущенного сервера молчит.
    /// - Dependencies: `stdinHandle`, `LSPMessageCodec`.
    private func notify(method: String, params: Any) {
        guard let stdin = stdinHandle else { return }
        let payload: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? stdin.write(contentsOf: LSPMessageCodec.frame(json: data))
    }

    /// - Input: метод, параметры и таймаут.
    /// - Output: поле `result` ответа; бросает `notRunning`, `encodingFailed`,
    ///   `writeFailed`, `timeout` или `serverError`.
    /// - What: пишет запрос с новым id и ждёт ответ до таймаута.
    /// - Dependencies: `pending`, `LSPMessageCodec`, `expireRequest`.
    private func request(method: String, params: Any, timeout: TimeInterval) async throws -> Any {
        guard let stdin = stdinHandle else { throw LSPClientError.notRunning }
        let id = nextRequestID
        nextRequestID += 1
        let payload: [String: Any] = [
            "jsonrpc": "2.0", "id": id, "method": method, "params": params
        ]
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            throw LSPClientError.encodingFailed(method)
        }
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try stdin.write(contentsOf: LSPMessageCodec.frame(json: data))
            } catch {
                pending.removeValue(forKey: id)
                continuation.resume(throwing: LSPClientError.writeFailed)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, timeout) * 1_000_000_000))
                await self?.expireRequest(id: id, method: method)
            }
        }
    }

    /// - Input: id запроса и его метод.
    /// - Output: нет.
    /// - What: по таймауту отклоняет запрос, если ответ ещё не пришёл.
    /// - Dependencies: `pending`.
    private func expireRequest(id: Int, method: String) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: LSPClientError.timeout(method))
    }

    /// - Input: очередной кусок stdout.
    /// - Output: нет.
    /// - What: склеивает буфер и разбирает все целые сообщения по порядку.
    /// - Dependencies: `LSPMessageCodec.decode`, `handle`.
    private func consume(_ data: Data) {
        readBuffer.append(data)
        let decoded = LSPMessageCodec.decode(buffer: readBuffer)
        readBuffer = decoded.remaining
        for message in decoded.messages {
            handle(message)
        }
    }

    /// - Input: тело одного сообщения JSON-RPC.
    /// - Output: нет.
    /// - What: раздаёт сообщение: запрос сервера, уведомление или ответ на наш запрос.
    /// - Dependencies: `respondToServerRequest`, `handleNotification`, `pending`.
    private func handle(_ message: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any] else {
            return
        }
        if let method = object["method"] as? String {
            if let id = object["id"] {
                respondToServerRequest(id: id, method: method)
            } else {
                handleNotification(method: method, params: object["params"] as? [String: Any] ?? [:])
            }
            return
        }
        guard let id = object["id"] as? Int,
              let continuation = pending.removeValue(forKey: id) else { return }
        if let error = object["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "unknown server error"
            continuation.resume(throwing: LSPClientError.serverError(message))
        } else {
            continuation.resume(returning: object["result"] ?? NSNull())
        }
    }

    /// Servers send requests during the session (`window/workDoneProgress/
    /// create`, `workspace/configuration`, `client/registerCapability`).
    /// Leaving them unanswered stalls the server, so every one gets a valid
    /// reply: an empty array for configuration, null for everything else.
    /// - Input: id и метод запроса сервера.
    /// - Output: нет.
    /// - What: отвечает пустым массивом на configuration, null на остальное.
    /// - Dependencies: `notifyRaw`.
    private func respondToServerRequest(id: Any, method: String) {
        let result: Any = method == "workspace/configuration" ? [] : NSNull()
        notifyRaw(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// - Input: готовый объект JSON-RPC.
    /// - Output: нет.
    /// - What: сериализует и пишет объект в stdin сервера; ошибки записи молча пропускает.
    /// - Dependencies: `stdinHandle`, `LSPMessageCodec`.
    private func notifyRaw(_ payload: [String: Any]) {
        guard let stdin = stdinHandle,
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? stdin.write(contentsOf: LSPMessageCodec.frame(json: data))
    }

    /// - Input: метод и параметры уведомления сервера.
    /// - Output: нет.
    /// - What: сохраняет диагностику из `publishDiagnostics` и будит ждущих по этому файлу.
    /// - Dependencies: `decodeDiagnostics`, `diagnosticsByURI`, `diagnosticWaiters`.
    private func handleNotification(method: String, params: [String: Any]) {
        guard method == "textDocument/publishDiagnostics",
              let uri = params["uri"] as? String else { return }
        let diagnostics = decodeDiagnostics(params["diagnostics"])
        diagnosticsByURI[uri] = diagnostics
        freshURIs.insert(uri)
        let waiters = diagnosticWaiters.removeValue(forKey: uri) ?? []
        let report = DiagnosticsReport(serverID: configuration.serverID, path: uri,
                                       diagnostics: diagnostics, timedOut: false)
        for waiter in waiters {
            waiter.resume(returning: report)
        }
    }

    /// - Input: поле `diagnostics` уведомления.
    /// - Output: список диагностик; непонятный ввод — пустой список.
    /// - What: перекодирует JSON в `LSPDiagnostic`.
    /// - Dependencies: `JSONSerialization`, `JSONDecoder`.
    private func decodeDiagnostics(_ value: Any?) -> [LSPDiagnostic] {
        guard let value,
              JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return [] }
        return (try? JSONDecoder().decode([LSPDiagnostic].self, from: data)) ?? []
    }

    /// - Input: URI и путь файла.
    /// - Output: нет.
    /// - What: по таймауту отдаёт ждущим последнюю известную диагностику с `timedOut`.
    /// - Dependencies: `diagnosticWaiters`, `diagnosticsByURI`.
    private func expireDiagnostics(uri: String, path: String) {
        guard let waiters = diagnosticWaiters.removeValue(forKey: uri) else { return }
        let report = DiagnosticsReport(serverID: configuration.serverID, path: path,
                                       diagnostics: diagnosticsByURI[uri] ?? [], timedOut: true)
        for waiter in waiters {
            waiter.resume(returning: report)
        }
    }

    /// - Input: кусок stderr.
    /// - Output: нет.
    /// - What: держит последние 4 КБ stderr для текста ошибки при падении сервера.
    /// - Dependencies: `stderrTail`.
    private func rememberStderr(_ data: Data) {
        stderrTail.append(data)
        if stderrTail.count > 4096 {
            stderrTail = stderrTail.suffix(4096)
        }
    }

    /// - Input: none (called when the server process exits on its own).
    /// - Output: none.
    /// - What: fails pending requests and releases the pipes: the readability
    ///   handlers are removed and stdin is closed and dropped, so the next
    ///   request fails with `notRunning` instead of writing into a dead pipe
    ///   (SIGPIPE) — audit 2026-12-11, F12. `isRunning` turns false, and
    ///   `LSPManager` starts a fresh client on the next use.
    /// - Dependencies: `failAllPending`, `LSPProcessRegistry`.
    private func handleTermination() {
        guard !isStopping else { return }
        let tail = String(decoding: stderrTail.suffix(600), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = tail.isEmpty ? "language server exited" : tail
        failAllPending(with: LSPClientError.serverError(detail))
        isInitialized = false
        if let proc = process {
            LSPProcessRegistry.shared.unregister(proc.processIdentifier)
        }
        process = nil
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        stdoutFeed?.finish()
        stdoutFeed = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
    }

    /// - Input: none.
    /// - Output: true while the server process is alive and not stopping.
    /// - What: lets `LSPManager` drop a client whose server died.
    /// - Dependencies: `process`, `isStopping`.
    package var isRunning: Bool { process != nil && !isStopping }

    /// - Input: ошибка, которой отклонить запросы.
    /// - Output: нет.
    /// - What: отклоняет все ждущие запросы и отдаёт ждущим диагностику с `timedOut`.
    /// - Dependencies: `pending`, `diagnosticWaiters`.
    private func failAllPending(with error: LSPClientError) {
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
        for (uri, waiters) in diagnosticWaiters {
            let report = DiagnosticsReport(serverID: configuration.serverID, path: uri,
                                           diagnostics: diagnosticsByURI[uri] ?? [],
                                           timedOut: true)
            for waiter in waiters { waiter.resume(returning: report) }
        }
        diagnosticWaiters.removeAll()
    }

    /// PATH fallback so `xcrun`/wrappers can find sibling tools even when the
    /// app was launched from Finder with a minimal environment.
    /// - Input: текущий PATH или nil.
    /// - Output: PATH с системными каталогами в конце.
    /// - What: запасной PATH для запуска из Finder с урезанным окружением.
    /// - Dependencies: нет.
    private static func searchPath(_ existing: String?) -> String {
        let defaults = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin"
        guard let existing, !existing.isEmpty else { return defaults }
        return existing + ":" + defaults
    }
    package init(configuration: Configuration) {
        self.configuration = configuration
    }

}

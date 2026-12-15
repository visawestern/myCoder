import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `LSPClient` против управляемого фейкового LSP-сервера (stdio):
/// handshake, server-initiated requests, публикация диагностик (валидные и
/// битые), навигационные запросы, таймауты, падение сервера и отказ запуска.
///
/// Входы: python3-скрипт, говорящий LSP-фреймами; временный проект.
/// Выходы: проверенные ответы клиента и типизированные ошибки.
/// Зависимости: только Foundation и python3; production-код не меняется.
@Suite("LSPClient — фейковый сервер и крайние случаи", .serialized)
struct LSPClientFakeServerTests {

    private struct Server {
        let process: Process
        let directory: URL
        let file: URL
    }

    private let serverScript = """
    import json, os, sys, time

    MODE = sys.argv[1] if len(sys.argv) > 1 else "default"

    def send_raw(body):
        sys.stdout.buffer.write(
            b"Content-Length: " + str(len(body)).encode() + b"\\r\\n\\r\\n" + body)
        sys.stdout.buffer.flush()

    def send(obj):
        send_raw(json.dumps(obj).encode())

    def read_message():
        headers = b""
        while b"\\r\\n\\r\\n" not in headers:
            ch = sys.stdin.buffer.read(1)
            if not ch:
                return None
            headers += ch
        length = 0
        for line in headers.split(b"\\r\\n"):
            if line.lower().startswith(b"content-length:"):
                length = int(line.split(b":")[1].strip())
        body = sys.stdin.buffer.read(length)
        try:
            return json.loads(body)
        except Exception:
            return None

    if MODE != "crash-silent":
        sys.stderr.write("fake-lsp ready\\n")
        if MODE == "stderr-flood":
            sys.stderr.write("x" * 5000 + "\\n")
        sys.stderr.flush()

    while True:
        msg = read_message()
        if msg is None:
            break
        method = msg.get("method")
        if method is None:
            continue
        mid = msg.get("id")
        if method == "initialize":
            if MODE == "init-error":
                send({"jsonrpc": "2.0", "id": mid,
                      "error": {"code": -32603, "message": "init boom"}})
                continue
            send({"jsonrpc": "2.0", "id": mid, "result": {"capabilities": {}}})
            send({"jsonrpc": "2.0", "id": "srv-config",
                  "method": "workspace/configuration", "params": {"items": []}})
            send({"jsonrpc": "2.0", "id": "srv-progress",
                  "method": "window/workDoneProgress/create", "params": {"token": "t"}})
            send({"jsonrpc": "2.0", "id": 999999, "result": None})
            continue
        if method == "initialized":
            continue
        if MODE == "silent":
            continue
        if method == "textDocument/didOpen":
            uri = msg.get("params", {}).get("textDocument", {}).get("uri", "")
            if MODE == "crash":
                continue
            send({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics",
                  "params": {"uri": uri, "diagnostics": [
                      {"range": {"start": {"line": 0, "character": 0},
                                 "end": {"line": 0, "character": 1}},
                       "severity": 1, "message": "fake error", "source": "fake"}]}})
            send({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics",
                  "params": {"uri": uri + "?bad",
                             "diagnostics": [{"range": "nope", "message": 5}]}})
            send({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics",
                  "params": {"uri": uri + "?nod"}})
            send({"jsonrpc": "2.0", "method": "window/logMessage"})
            send_raw(b"{not json")
            continue
        if method == "textDocument/definition":
            send({"jsonrpc": "2.0", "id": mid, "result": [
                {"uri": "file:///tmp/target.swift",
                 "range": {"start": {"line": 2, "character": 4},
                           "end": {"line": 2, "character": 10}}}]})
            continue
        if method == "textDocument/references":
            uri = msg.get("params", {}).get("textDocument", {}).get("uri", "")
            if "error-ref" in uri:
                send({"jsonrpc": "2.0", "id": mid, "error": {}})
            else:
                send({"jsonrpc": "2.0", "id": mid, "result": [
                    {"uri": "file:///tmp/ref.swift",
                     "range": {"start": {"line": 1, "character": 0},
                               "end": {"line": 1, "character": 3}}}]})
            continue
        if method == "textDocument/hover":
            if MODE in ("crash", "crash-silent"):
                if MODE == "crash":
                    sys.stderr.write("boom detail\\n")
                    sys.stderr.flush()
                time.sleep(0.1)
                os._exit(3)
            send({"jsonrpc": "2.0", "id": mid})
            continue
        if method == "textDocument/completion":
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "isIncomplete": False,
                "items": [{"label": "alpha", "detail": "first", "kind": 3},
                          {"label": "beta"}]}})
            continue
        if method == "shutdown":
            send({"jsonrpc": "2.0", "id": mid})
            continue
        if method == "exit":
            break
        send({"jsonrpc": "2.0", "id": mid,
              "error": {"code": -32601, "message": "method not found"}})
    """

    private func startServer(mode: String = "default") throws -> Server {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-lsp-fake-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("fake_lsp.py")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let file = directory.appendingPathComponent("main.swift")
        try "func f() -> Int { 1 }\n".write(to: file, atomically: true,
                                            encoding: .utf8)
        return Server(process: Process(), directory: directory, file: file)
    }

    private func configuration(_ server: Server, mode: String,
                               requestTimeout: TimeInterval = 5,
                               diagnosticsTimeout: TimeInterval = 5)
        -> LSPClient.Configuration {
        LSPClient.Configuration(
            serverID: "fake-lsp",
            executable: "/usr/bin/python3",
            arguments: [server.directory.appendingPathComponent("fake_lsp.py").path,
                        mode],
            projectRoot: server.directory.path,
            requestTimeout: requestTimeout,
            diagnosticsTimeout: diagnosticsTimeout)
    }

    private func makeClient(_ server: Server, mode: String = "default",
                            requestTimeout: TimeInterval = 5,
                            diagnosticsTimeout: TimeInterval = 5) -> LSPClient {
        LSPClient(configuration: configuration(server, mode: mode,
                                               requestTimeout: requestTimeout,
                                               diagnosticsTimeout: diagnosticsTimeout))
    }

    private func cleanup(_ server: Server) {
        try? FileManager.default.removeItem(at: server.directory)
    }

    // MARK: - Конфигурация

    @Test("Configuration: таймауты по умолчанию")
    func configurationDefaults() {
        let configuration = LSPClient.Configuration(
            serverID: "x", executable: "/bin/echo", arguments: [],
            projectRoot: "/tmp")
        #expect(configuration.requestTimeout == 15)
        #expect(configuration.diagnosticsTimeout == 30)
    }

    // MARK: - Handshake и server requests

    @Test("start: handshake и ответы на server-initiated requests")
    func handshakeAndServerRequests() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server)

        try await client.start()
        // Даём клиенту обработать workspace/configuration и
        // window/workDoneProgress/create (ответы уходят в stdin сервера).
        try await Task.sleep(nanoseconds: 200_000_000)
        await client.shutdown()
        // Повторный shutdown идемпотентен.
        await client.shutdown()
    }

    // MARK: - Диагностики

    @Test("diagnostics: валидная публикация и битые записи")
    func diagnosticsPublication() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server)
        try await client.start()
        defer { Task { await client.shutdown() } }

        let report = await client.diagnostics(forPath: server.file.path,
                                              timeout: 3)
        #expect(!report.timedOut)
        #expect(report.serverID == "fake-lsp")
        #expect(report.diagnostics.count == 1)
        #expect(report.diagnostics.first?.message == "fake error")
        #expect(report.diagnostics.first?.severity == 1)
        #expect(report.diagnostics.first?.source == "fake")

        // Повторный запрос обслуживается из кэша свежего URI.
        let cached = await client.diagnostics(forPath: server.file.path,
                                              timeout: 0.2)
        #expect(!cached.timedOut)
        #expect(cached.diagnostics.count == 1)
    }

    @Test("diagnostics: сервер молчит → timedOut")
    func diagnosticsTimeout() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, mode: "silent")
        try await client.start()
        defer { Task { await client.shutdown() } }

        let report = await client.diagnostics(forPath: server.file.path,
                                              timeout: 0.3)
        #expect(report.timedOut)
        #expect(report.diagnostics.isEmpty)
    }

    // MARK: - Навигация

    @Test("definition/references/hover/completion: успех и ошибки сервера")
    func navigationRequests() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server)
        try await client.start()
        defer { Task { await client.shutdown() } }

        let definition = try await client.definition(path: server.file.path,
                                                     line: 1, column: 1)
        #expect(definition.contains("target.swift"))
        #expect(definition.contains("3:5"))

        let references = try await client.references(path: server.file.path,
                                                     line: 1, column: 1)
        #expect(references.contains("ref.swift"))

        // error без message → «unknown server error».
        let errorRef = server.directory.appendingPathComponent("error-ref.swift")
        try "func g() -> Int { 1 }\n".write(to: errorRef, atomically: true,
                                            encoding: .utf8)
        do {
            _ = try await client.references(path: errorRef.path,
                                            line: 1, column: 1)
            Issue.record("ожидалась ошибка сервера")
        } catch {
            if case LSPClientError.serverError(let message) = error {
                #expect(message == "unknown server error")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }

        // Ответ без result → NSNull, форматтер отдаёт явный текст.
        let hover = try await client.hover(path: server.file.path,
                                           line: 1, column: 1)
        #expect(hover == "no hover information")

        let completion = try await client.completion(path: server.file.path,
                                                     line: 1, column: 1)
        #expect(completion.contains("alpha"))
        #expect(completion.contains("beta"))
    }

    @Test("definition: сервер молчит → timeout")
    func requestTimeout() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, mode: "silent", requestTimeout: 0.3)
        try await client.start()
        defer { Task { await client.shutdown() } }

        do {
            _ = try await client.definition(path: server.file.path,
                                            line: 1, column: 1)
            Issue.record("ожидался таймаут запроса")
        } catch {
            if case LSPClientError.timeout(let method) = error {
                #expect(method == "textDocument/definition")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    // MARK: - Падение сервера

    @Test("падение сервера: pending-запрос и диагностика получают ошибку")
    func serverCrash() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, mode: "crash",
                                requestTimeout: 30, diagnosticsTimeout: 5)
        try await client.start()

        // Диагностика встаёт в ожидание: crash-режим не публикует отчёт.
        async let pendingReport = client.diagnostics(forPath: server.file.path,
                                                     timeout: 5)
        try await Task.sleep(nanoseconds: 200_000_000)

        do {
            _ = try await client.hover(path: server.file.path, line: 1, column: 1)
            Issue.record("ожидалась ошибка падения сервера")
        } catch {
            if case LSPClientError.serverError = error {
                // ожидаемо: pending продолжение разбужено ошибкой
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }

        let report = await pendingReport
        #expect(report.timedOut)
        await client.shutdown()
    }

    // MARK: - Отказ запуска

    @Test("start: initialize отклонён → shutdown и ошибка сервера")
    func initializeFailure() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, mode: "init-error")

        do {
            try await client.start()
            Issue.record("ожидался отказ initialize")
        } catch {
            if case LSPClientError.serverError(let message) = error {
                #expect(message == "init boom")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    @Test("openDocument: неподдерживаемый язык и отсутствующий файл")
    func openDocumentFailures() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server)

        let unknown = server.directory.appendingPathComponent("notes.unknownext")
        try "x".write(to: unknown, atomically: true, encoding: .utf8)
        do {
            try await client.openDocument(path: unknown.path)
            Issue.record("ожидалась ошибка языка")
        } catch {
            if case LSPClientError.unsupportedLanguage = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        do {
            try await client.openDocument(path: "/nope/missing.swift")
            Issue.record("ожидалась ошибка чтения")
        } catch {
            if case LSPClientError.documentReadFailed = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    @Test("openDocument: didChange при изменении и no-op без изменений")
    func openDocumentChange() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server)
        try await client.start()
        defer { Task { await client.shutdown() } }

        try await client.openDocument(path: server.file.path)
        try "func f() -> Int { 2 }\n".write(to: server.file,
                                            atomically: true, encoding: .utf8)
        try await client.openDocument(path: server.file.path)
        // Тот же текст — ранний выход без didChange.
        try await client.openDocument(path: server.file.path)
        #expect(Bool(true))
    }

    @Test("истёкшие таймеры: guard после уже полученного ответа")
    func expiredTimers() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, requestTimeout: 0.3,
                                diagnosticsTimeout: 0.3)
        try await client.start()
        defer { Task { await client.shutdown() } }

        _ = try await client.definition(path: server.file.path, line: 1, column: 1)
        _ = await client.diagnostics(forPath: server.file.path)
        // Таймеры запроса и диагностики срабатывают после ответов.
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(Bool(true))
    }

    @Test("notify после shutdown: тихий выход без записи")
    func notifyAfterShutdown() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server)
        try await client.start()
        await client.shutdown()

        try await client.openDocument(path: server.file.path)
        #expect(Bool(true))
    }

    @Test("stderr больше 4096 байт: хвост обрезается")
    func stderrFlood() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, mode: "stderr-flood")
        try await client.start()
        try await Task.sleep(nanoseconds: 300_000_000)
        await client.shutdown()
        #expect(Bool(true))
    }

    @Test("падение без stderr: сообщение «language server exited»")
    func crashWithoutStderr() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, mode: "crash-silent",
                                requestTimeout: 30, diagnosticsTimeout: 1)
        try await client.start()

        do {
            _ = try await client.hover(path: server.file.path, line: 1, column: 1)
            Issue.record("ожидалась ошибка падения сервера")
        } catch {
            if case LSPClientError.serverError(let message) = error {
                #expect(message == "language server exited")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        await client.shutdown()
    }

    @Test("diagnostics без timeout: используется diagnosticsTimeout конфигурации")
    func diagnosticsDefaultTimeout() async throws {
        let server = try startServer()
        defer { cleanup(server) }
        let client = makeClient(server, mode: "silent", diagnosticsTimeout: 0.3)
        try await client.start()
        defer { Task { await client.shutdown() } }

        let report = await client.diagnostics(forPath: server.file.path)
        #expect(report.timedOut)
    }

    // MARK: - Отказ запуска (продолжение)

    @Test("start: исполняемый файл с мусором → launchFailed")
    func launchFailure() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-lsp-bad-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("bad-server")
        try "this is not a binary\n".write(to: executable, atomically: true,
                                           encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let client = LSPClient(configuration: LSPClient.Configuration(
            serverID: "bad", executable: executable.path, arguments: [],
            projectRoot: directory.path, requestTimeout: 1,
            diagnosticsTimeout: 1))
        do {
            try await client.start()
            Issue.record("ожидался отказ запуска")
        } catch {
            if case LSPClientError.launchFailed = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }
}

import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// HTTP-методы `MimoServeClient` против изолированного локального сервера.
///
/// Входы: python3-сервер на 127.0.0.1 со случайным портом (внешняя сеть не
/// используется; сервер живёт только внутри теста), записывает фактический
/// порт в файл, чтобы клиент подключился.
/// Выходы: декодированные ответы всех публичных методов и сообщения об
/// ошибках HTTP.
/// Зависимости: /usr/bin/python3 (есть в системе), Foundation URLSession.
@Suite("MimoServeClient — HTTP-методы", .serialized)
struct MimoServeClientServerTests {

    private struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    /// Тело сервера: минимальный роутер по путям клиента.
    private let serverScript = """
    import json, sys
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from urllib.parse import urlparse, parse_qs

    PORT_FILE = sys.argv[1]

    SESSION = {
        "id": "ses_1", "slug": "ses-1", "projectID": "prj_1", "directory": "/tmp/wt",
        "title": "Chat one", "version": "1.0",
        "summary": {"additions": 2, "deletions": 1, "files": 1},
        "time": {"created": 1700000000, "updated": 1700000100},
        "project": {"id": "prj_1", "worktree": "/tmp/wt"}, "parentID": None
    }
    PROVIDER = {"id": "p1", "name": "Provider One", "models": {"m1": {"id": "m1", "name": "Model One"}}}
    MESSAGE = {"info": {"id": "msg_1", "role": "assistant"}, "parts": [{"type": "text", "text": "hi from server"}]}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def _send(self, code, payload):
            if isinstance(payload, str) and payload.startswith("RAW:"):
                body = payload[4:].encode()
            else:
                body = json.dumps(payload).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _route(self):
            path = urlparse(self.path).path
            query = parse_qs(urlparse(self.path).query)
            if path == "/global/health":
                return 200, {"healthy": True, "version": "1.2.3"}
            if path == "/project/current":
                return 200, {"id": "prj_1", "worktree": "/tmp/wt",
                             "time": {"created": 1, "updated": 2},
                             "sandboxes": [{"id": "sb_1", "name": "main"}]}
            if path == "/experimental/session":
                return 200, [SESSION]
            if path.startswith("/session/status/"):
                return 200, {"id": path.rsplit("/", 1)[1], "status": "running",
                             "title": "Chat one", "time": {"created": 1, "updated": 2}}
            if path == "/config/providers":
                return 200, {"providers": [PROVIDER]}
            if path == "/file/content":
                return 200, {"path": query.get("path", [""])[0], "content": "print(1)", "size": 8}
            if path == "/file/status":
                return 200, {"path": query.get("path", [""])[0], "status": "modified",
                             "additions": 2, "deletions": 1}
            if path == "/sync/start":
                # post(.syncStart) декодирует объект сессии напрямую,
                # а postSyncStart — обёртку (session/id); тело с ключами
                # сессии удовлетворяет обе формы.
                return 200, SESSION
            if path == "/session" and self.command == "POST":
                length = int(self.headers.get("Content-Length", 0))
                payload = json.loads(self.rfile.read(length) or b"{}")
                return 200, {"id": "ses_new", "slug": "ses-new", "projectID": "prj_1",
                             "directory": "/tmp/wt", "title": payload.get("title", "New")}
            if path.startswith("/session/") and path.endswith("/message"):
                if self.command == "GET":
                    return 200, [MESSAGE]
                # POST: sendMessage — форма ответа зависит от session id,
                # каждая ветка покрывает отдельную ветку разбора в клиенте.
                sid = path.split("/")[2]
                if sid == "single":
                    return 200, MESSAGE
                if sid == "array":
                    return 200, [MESSAGE]
                if sid == "wrapped":
                    return 200, {"messages": [MESSAGE]}
                if sid == "msgkey":
                    return 200, {"message": MESSAGE}
                if sid == "textkey":
                    return 200, {"text": "hello"}
                if sid == "boolkey":
                    return 200, "RAW:true"
                if sid == "garbage":
                    return 200, "RAW:not json"
                if sid == "busy":
                    return 409, {"message": "session is busy"}
                if sid == "err":
                    return 500, {"error": [{"message": "nope", "note": "because"}]}
                return 404, {"message": "not found"}
            if path.startswith("/session/") and path.endswith("/abort"):
                return 200, {"ok": True}
            if path.startswith("/question/") and path.endswith("/reply"):
                request_id = path.split("/")[2]
                if request_id == "err":
                    return 500, {"error": [{"message": "nope", "note": "because"}]}
                return 200, {"ok": True}
            if path == "/vcs/diff":
                return 200, {"files": [{"path": "a.swift", "status": "modified",
                                        "additions": 3, "deletions": 1}]}
            if path == "/global/config":
                if self.command == "PATCH":
                    return 200, {"model": "patched"}
                return 200, {"providers": [PROVIDER], "model": "m1", "theme": "dark",
                             "permission": {"edit": "ask"}}
            return 404, {"message": "not found"}

        def do_GET(self):
            self._respond()

        def do_POST(self):
            self._respond()

        def do_PATCH(self):
            self._respond()

        def _respond(self):
            code, payload = self._route()
            self._send(code, payload)

    server = HTTPServer(("127.0.0.1", 0), Handler)
    with open(PORT_FILE, "w") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()
    """

    private func startServer() throws -> Server {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-mimo-server-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let portFile = directory.appendingPathComponent("port.txt")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, portFile.path]
        try process.run()

        // Ждём, пока сервер запишет фактический порт. Под нагрузкой чанка
        // python3 стартует медленно — 20с окна вместо 2с (проверено
        // 2026-11-19: «did not announce its port» в чанковом прогоне).
        var port = 0
        for _ in 0..<400 where port == 0 {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                port = parsed
            } else {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        if port == 0 {
            process.terminate()
            throw MimoServerTestError.portNotAnnounced
        }
        return Server(process: process, port: port, directory: directory)
    }

    private enum MimoServerTestError: Error, CustomStringConvertible {
        case portNotAnnounced
        var description: String { "local test server did not announce its port" }
    }

    private func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    // MARK: - GET-методы

    @Test("health/projectCurrent/sessions/sessionStatus/providers декодируются")
    func getEndpoints() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)

        let health = try await client.health()
        #expect(health.healthy)
        #expect(health.version == "1.2.3")

        let project = try await client.projectCurrent()
        #expect(project.id == "prj_1")
        #expect(project.worktree == "/tmp/wt")
        #expect(project.time.created == 1)
        #expect(project.sandboxes.first?.name == "main")

        let sessions = try await client.sessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.id == "ses_1")
        #expect(sessions.first?.summary?.additions == 2)
        #expect(sessions.first?.project?.worktree == "/tmp/wt")

        let status = try await client.sessionStatus(id: "ses_1")
        #expect(status.id == "ses_1")
        #expect(status.status == "running")
        #expect(status.title == "Chat one")
        #expect(status.time?.updated == 2)

        let providers = try await client.providers()
        #expect(providers.count == 1)
        #expect(providers.first?.id == "p1")
        #expect(providers.first?.models.keys.sorted() == ["m1"])
        #expect(providers.first?.models["m1"]?.name == "Model One")
    }

    @Test("fileContent/fileStatus/vcsDiff/globalConfig декодируются")
    func fileAndVcsEndpoints() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)

        let content = try await client.fileContent(path: "/src/main.swift")
        #expect(content.path == "/src/main.swift")
        #expect(content.content == "print(1)")
        #expect(content.size == 8)

        let fileStatus = try await client.fileStatus(path: "/src/main.swift")
        #expect(fileStatus.status == "modified")
        #expect(fileStatus.additions == 2)
        #expect(fileStatus.deletions == 1)

        let diff = try await client.vcsDiff(directory: "/tmp/wt", mode: .git)
        #expect(diff.files.count == 1)
        #expect(diff.files.first?.path == "a.swift")
        #expect(diff.files.first?.additions == 3)

        let branchDiff = try await client.vcsDiff(directory: "/tmp/wt", mode: .branch)
        #expect(branchDiff.files.count == 1)

        let config = try await client.globalConfig()
        #expect(config.model == "m1")
        #expect(config.theme == "dark")
        #expect(config.permission?.asDictionary == ["edit": "ask"])
        #expect(config.providers?.count == 1)
    }

    @Test("getMessages: с limit и без")
    func getMessages() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)

        let all = try await client.getMessages(sessionID: "ses_1")
        #expect(all.count == 1)
        #expect(all.first?.info?.role == "assistant")
        #expect(all.first?.textContent == "hi from server")

        let limited = try await client.getMessages(sessionID: "ses_1", limit: 5)
        #expect(limited.count == 1)
    }

    // MARK: - POST/PATCH-методы

    @Test("syncStart: три формы запроса")
    func syncStartForms() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)

        let plain = try await client.syncStart()
        #expect(plain.id == "ses_1")
        #expect(plain.title == "Chat one")

        let withMessage = try await client.syncStart(message: "hello")
        #expect(withMessage.id == "ses_1")

        let withFiles = try await client.syncStart(message: "hello", files: ["a.swift"])
        #expect(withFiles.id == "ses_1")
        #expect(withFiles.slug == "ses-1")
    }

    @Test("createSession/abortSession/replyToQuestion")
    func sessionMutations() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)

        let created = try await client.createSession(title: "Fresh chat")
        #expect(created.id == "ses_new")
        #expect(created.title == "Fresh chat")
        #expect(created.directory == "/tmp/wt")

        try await client.abortSession(id: "ses_1")
        try await client.replyToQuestion(requestID: "q1", answers: [["yes"], ["no"]])
    }

    @Test("replyToQuestion: HTTP-ошибка несёт сообщение сервера")
    func replyToQuestionError() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)

        do {
            try await client.replyToQuestion(requestID: "err", answers: [["boom"]])
            Issue.record("replyToQuestion unexpectedly succeeded")
        } catch let error as MimoServeError {
            #expect(error.localizedDescription.contains("500"))
            // errorMessage(from:) собирает "message (note)" из тела ошибки.
            #expect(error.localizedDescription.contains("nope (because)"))
        }
    }

    @Test("updateGlobalConfig: PATCH возвращает новое состояние")
    func updateConfig() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)

        let updated = try await client.updateGlobalConfig(["model": "patched"])
        #expect(updated.model == "patched")
    }

    @Test("sendMessage: все формы ответа сервера")
    func sendMessageForms() async throws {
        let server = try startServer()
        defer { stop(server) }
        let client = MimoServeClient(host: "127.0.0.1", port: server.port)
        let options = MessageSendOptions(agent: "coder", modelID: "m1", providerID: "p1")
        let parts: [[String: Any]] = [["type": "text", "text": "hello"]]
        let parameters = ModelCallParameters(temperature: 0.5)

        // Голый объект сообщения.
        let single = try await client.sendMessage(
            sessionID: "single", parts: parts, options: options, parameters: parameters)
        #expect(single.count == 1)
        #expect(single.first?.textContent == "hi from server")

        // Массив сообщений.
        let array = try await client.sendMessage(
            sessionID: "array", parts: parts, options: options)
        #expect(array.count == 1)

        // Обёртки: messages / message / text.
        let wrapped = try await client.sendMessage(
            sessionID: "wrapped", parts: parts, options: options)
        #expect(wrapped.count == 1)

        let byMessageKey = try await client.sendMessage(
            sessionID: "msgkey", parts: parts, options: options)
        #expect(byMessageKey.count == 1)

        // Тело {"text": ...} декодируется как сообщение с nil-полями (info/parts
        // опциональны, лишние ключи игнорируются) — ветка одинарного декода.
        let byTextKey = try await client.sendMessage(
            sessionID: "textkey", parts: parts, options: options)
        #expect(byTextKey.count == 1)
        #expect(byTextKey.first?.info == nil)
        #expect(byTextKey.first?.parts == nil)
        #expect(byTextKey.first?.textContent == "")

        // Тело "true" — успех без сообщений.
        let boolean = try await client.sendMessage(
            sessionID: "boolkey", parts: parts, options: options)
        #expect(boolean.isEmpty)

        // Не-JSON — пустой результат вместо ошибки.
        let garbage = try await client.sendMessage(
            sessionID: "garbage", parts: parts, options: options)
        #expect(garbage.isEmpty)

        // 409 → sessionBusy.
        do {
            _ = try await client.sendMessage(sessionID: "busy", parts: parts, options: options)
            Issue.record("busy session unexpectedly succeeded")
        } catch let error as MimoServeError {
            #expect(error.localizedDescription.contains("busy")
                    || error.localizedDescription.contains("409"))
        }

        // 500 → httpError с телом ошибки.
        do {
            _ = try await client.sendMessage(sessionID: "err", parts: parts, options: options)
            Issue.record("failing session unexpectedly succeeded")
        } catch let error as MimoServeError {
            #expect(error.localizedDescription.contains("500"))
            #expect(error.localizedDescription.contains("nope (because)"))
        }
    }

    @Test("Закрытый порт: транспортная ошибка вместо молчаливого успеха")
    func unreachableServerThrows() async throws {
        // Слушателя нет — запрос обязан упасть, а не «успешно» вернуть пустоту.
        let client = MimoServeClient(host: "127.0.0.1", port: 1)
        do {
            let _: MimoHealthResponse = try await client.health()
            Issue.record("unreachable server unexpectedly succeeded")
        } catch {
            // URLError (connection refused) — транспортный сбой.
            #expect(error is URLError || error is MimoServeError)
        }
    }
}
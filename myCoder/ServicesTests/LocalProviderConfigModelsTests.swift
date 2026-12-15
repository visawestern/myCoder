import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `LocalProviderLogic.fetchModels` и парсеров моделей Ollama /
/// OpenCode / STRATA через изолированный локальный сервер, а также сохранение
/// пароля в UserDefaults для basic-auth.
///
/// Входы: python3-сервер на 127.0.0.1 с тремя формами ответов, уникальные
/// UserDefaults-идентификаторы. Выходы: проверенные списки моделей и заголовки.
@MainActor
@Suite("LocalProviderConfig — fetchModels и пароль", .serialized)
struct LocalProviderConfigModelsTests {

    private let serverScript = """
    import json, sys
    from http.server import BaseHTTPRequestHandler, HTTPServer

    MODE = sys.argv[2] if len(sys.argv) > 2 else "ollama"

    OLLAMA = {"models": [{"name": "qwen3:latest"}, {"name": "llama3:8b"}]}
    OPENCODE = {"providers": [{"id": "opencode", "models": {
        "m1": {"name": "Sonnet"}, "m2": {"name": "Opus"}}}]}
    STRATA = {"object": "list", "data": [{"id": "strata-a"}, {"id": "strata-b"}]}

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _s(self, code, payload):
            b = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)

        def do_GET(self):
            auth = self.headers.get("Authorization", "")
            if MODE == "auth-required" and not auth.startswith("Basic "):
                return self._s(401, {"error": "unauthorized"})
            if self.path.startswith("/api/tags"):
                if MODE == "garbage":
                    return self._s(200, b"not json")
                return self._s(200, OLLAMA)
            if self.path.startswith("/config/providers"):
                if MODE == "garbage":
                    return self._s(200, b"not json")
                return self._s(200, OPENCODE)
            if self.path.startswith("/v1/models"):
                if MODE == "garbage":
                    return self._s(200, b"not json")
                return self._s(200, STRATA)
            return self._s(404, {"error": "nf"})

    server = HTTPServer(("127.0.0.1", 0), H)
    with open(sys.argv[1], "w") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()
    """

    private struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    private func startServer(mode: String) throws -> Server {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-local-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let portFile = directory.appendingPathComponent("port.txt")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, portFile.path, mode]
        try process.run()

        var port = 0
        for _ in 0..<100 where port == 0 {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                port = parsed
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        if port == 0 {
            process.terminate()
            throw LocalServerError.portNotAnnounced
        }
        return Server(process: process, port: port, directory: directory)
    }

    private enum LocalServerError: Error { case portNotAnnounced }

    private func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    private func config(_ kind: LocalProviderKind, port: Int,
                        username: String = "") -> LocalProviderConfig {
        LocalProviderConfig(id: "l1", kind: kind, host: "127.0.0.1", port: port,
                            isEnabled: true, models: [], username: username)
    }

    // MARK: - fetchModels

    @Test("fetchModels: ollama, openCode и strata")
    func fetchModelsKinds() async throws {
        for (kind, mode, expected) in [
            (LocalProviderKind.ollama, "ollama", ["qwen3:latest", "llama3:8b"]),
            (LocalProviderKind.openCode, "opencode", ["m1", "m2"]),
            (LocalProviderKind.strata, "strata", ["strata-a", "strata-b"])
        ] {
            let server = try startServer(mode: mode)
            let models = await LocalProviderLogic.fetchModels(
                for: config(kind, port: server.port))
            #expect(models == expected)
            stop(server)
        }
    }

    @Test("fetchModels: не-JSON и невалидный HTTP")
    func fetchModelsFailures() async throws {
        // Не-JSON → парсер возвращает nil.
        let garbage = try startServer(mode: "garbage")
        let empty = await LocalProviderLogic.fetchModels(for: config(.ollama, port: garbage.port))
        #expect(empty == nil)
        stop(garbage)

    }

    @Test("fetchModels: отказ соединения")
    func fetchModelsConnectionFailed() async {
        // Закрытый порт — connect refused → nil.
        let models = await LocalProviderLogic.fetchModels(for: config(.ollama, port: 1))
        #expect(models == nil)
    }

    @Test("fetchModels: basic-auth заголовок уходит на сервер")
    func fetchModelsWithAuth() async throws {
        let server = try startServer(mode: "auth-required")

        // Без пароля сервер ответит 401 → nil.
        let anonymous = config(.ollama, port: server.port)
        #expect(await LocalProviderLogic.fetchModels(for: anonymous) == nil)

        // С паролем в UserDefaults — 200 и модели.
        let withPassword = config(.ollama, port: server.port, username: "user")
        try withPassword.savePassword("secret")
        defer { try? withPassword.savePassword("") }
        #expect(await LocalProviderLogic.fetchModels(for: withPassword) == ["qwen3:latest", "llama3:8b"])
        stop(server)
    }

    // MARK: - basicAuthHeader / authHeaders

    @Test("basicAuthHeader: пустой пароль и кодирование")
    func basicAuth() {
        #expect(LocalProviderConfig.basicAuthHeader(username: "u", password: "") == nil)
        let header = LocalProviderConfig.basicAuthHeader(username: "user", password: "pass")
        let credentials = "user:pass"
        let expected = "Basic " + Data(credentials.utf8).base64EncodedString()
        #expect(header == expected)
    }

    @Test("authHeaders: без имени пользователя — пусто")
    func authHeadersWithoutUsername() {
        // username пустой → заголовков нет, даже если пароль сохранён.
        let config = self.config(.ollama, port: 1, username: "")
        #expect(config.authHeaders().isEmpty)
    }

    @Test("savePassword: сохранение и очистка в UserDefaults")
    func savePasswordRoundTrip() throws {
        let config = self.config(.ollama, port: 1, username: "user")
        // Очистка на всякий случай.
        try config.savePassword("")

        try config.savePassword("secret-value")
        let stored = try? ProviderAPIKeyStore.shared.getSecret(
            identifier: config.passwordStoreIdentifier)
        #expect(stored == "secret-value")

        // Пустая строка удаляет секрет.
        try config.savePassword("")
        let cleared = try? ProviderAPIKeyStore.shared.getSecret(
            identifier: config.passwordStoreIdentifier)
        #expect(cleared == nil)

        // После сохранения заголовок формируется.
        try config.savePassword("pw")
        #expect(config.authHeaders()["Authorization"]?.hasPrefix("Basic ") == true)
        try config.savePassword("")
    }
}
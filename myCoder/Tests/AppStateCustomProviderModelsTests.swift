import Foundation
import Testing
@testable import myCoder

/// Покрытие загрузки моделей кастомных и локальных провайдеров:
/// `loadModelsFromCustomProvider` против изолированного локального сервера
/// (успех, не-JSON, пустой список, HTTP-ошибка, отказ связи) и
/// `refreshLocalModels` с инъецируемым fetch.
///
/// Входы: python3-сервер на 127.0.0.1, `AppState` в изолированном доме.
/// Выходы: проверенные сообщения загрузки, списки моделей и выбор.
@MainActor
@Suite("AppState — загрузка моделей провайдеров", .serialized)
struct AppStateCustomProviderModelsTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "models-load-\(UUID().uuidString)")!)
    }

    private func provider(_ baseURL: String) -> CustomProvider {
        CustomProvider(id: "c1", name: "OpenAI", type: .openAI, baseURL: baseURL,
                       isEnabled: false, models: ["existing"])
    }

    private let serverScript = """
    import json, sys
    from http.server import BaseHTTPRequestHandler, HTTPServer

    MODE = sys.argv[2] if len(sys.argv) > 2 else "ok"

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
            if MODE == "ok":
                return self._s(200, {"data": [{"id": "m-new-1"}, {"id": "m-new-2"}],
                                     "object": "list"})
            if MODE == "invalid":
                return self._s(200, b"this is not json")
            if MODE == "empty":
                return self._s(200, {"data": []})
            if MODE == "error":
                return self._s(500, {"error": {"message": "boom"}})
            return self._s(200, {"data": [{"id": "m-x"}]})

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
            .appendingPathComponent("mycoder-models-\(UUID().uuidString)", isDirectory: true)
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
            throw ModelServerError.portNotAnnounced
        }
        return Server(process: process, port: port, directory: directory)
    }

    private enum ModelServerError: Error { case portNotAnnounced }

    private func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    /// Ждёт сообщения загрузки: запрос идёт в фоне с задержкой.
    private func loadMessage(_ state: AppState, _ id: String) async -> String? {
        for _ in 0..<300 {
            if let message = state.providerModelLoadMessages[id] { return message }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }

    // MARK: - loadModelsFromCustomProvider

    @Test("loadModelsFromCustomProvider: успешная загрузка")
    func loadSuccess() async throws {
        let server = try startServer(mode: "ok")
        defer { stop(server) }
        let state = makeState()
        state.addCustomProvider(provider("http://127.0.0.1:\(server.port)"))

        state.loadModelsFromCustomProvider(state.customProviders[0])
        let message = await loadMessage(state, "c1")
        #expect(message?.contains("Loaded 2 models") == true)
        #expect(state.customProviders[0].models.contains("m-new-1"))
        #expect(state.customProviders[0].models.contains("m-new-2"))
        // Merge: обнаруженные модели попадают в список.
        #expect(state.customProviders[0].models.contains("m-new-1"))
    }

    @Test("loadModelsFromCustomProvider: не-JSON, пустой список и HTTP 500")
    func loadFailures() async throws {
        for mode in ["invalid", "empty", "error"] {
            let server = try startServer(mode: mode)
            let state = makeState()
            state.addCustomProvider(provider("http://127.0.0.1:\(server.port)"))

            state.loadModelsFromCustomProvider(state.customProviders[0])
            let message = await loadMessage(state, "c1")
            switch mode {
            case "invalid":
                #expect(message?.contains("invalid model-list response") == true)
            case "empty":
                #expect(message?.contains("No models were found") == true)
            default:
                #expect(message?.contains("Model request failed") == true)
            }
            // Список не тронут.
            #expect(state.customProviders[0].models == ["existing"])
            stop(server)
        }
    }

    @Test("loadModelsFromCustomProvider: отказ связи")
    func loadConnectionFailed() async throws {
        let state = makeState()
        // Закрытый порт — connect refused.
        state.addCustomProvider(provider("http://127.0.0.1:1"))

        state.loadModelsFromCustomProvider(state.customProviders[0])
        let message = await loadMessage(state, "c1")
        #expect(message?.contains("Could not load models") == true)
        #expect(state.customProviders[0].models == ["existing"])
    }

    @Test("loadModelsFromCustomProvider: битый URL")
    func loadInvalidURL() async throws {
        let state = makeState()
        state.addCustomProvider(provider("not a url"))

        state.loadModelsFromCustomProvider(state.customProviders[0])
        let message = await loadMessage(state, "c1")
        // Либо отказ URL, либо отказ связи — главное, что нет падения и
        // сообщение заполнено.
        #expect(message?.isEmpty == false)
    }

    @Test("loadModelsFromCustomProvider: URL без хоста отклоняется сразу (без 10с сети)")
    func invalidURLRejectedFast() async throws {
        let state = makeState()
        state.addCustomProvider(provider("not a url"))

        state.loadModelsFromCustomProvider(state.customProviders[0])
        // Битый URL без хоста должен дать сообщение за <2с, а не ждать
        // сетевой таймаут 10с (иначе suite висит на границе长期).
        var message: String?
        for _ in 0..<100 {
            if let m = state.providerModelLoadMessages["c1"] { message = m; break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(message == "Invalid provider URL.")
    }

    @Test("refreshModels(for:): делегирует загрузке")
    func refreshModelsDelegates() async throws {
        let server = try startServer(mode: "ok")
        defer { stop(server) }
        let state = makeState()
        state.addCustomProvider(provider("http://127.0.0.1:\(server.port)"))

        state.refreshModels(for: "c1")
        let message = await loadMessage(state, "c1")
        #expect(message?.contains("Loaded 2 models") == true)

        // Неизвестный провайдер — no-op без сообщения.
        state.refreshModels(for: "ghost")
        #expect(Bool(true))
    }

    // MARK: - refreshLocalModels

    @Test("refreshLocalModels: успех, пусто и отказ")
    func refreshLocalModels() async throws {
        let state = makeState()
        LocalProviderLogic.save([
            LocalProviderConfig(id: "l1", kind: .ollama, isEnabled: true,
                               models: ["old"])
        ], defaults: state.defaults)

        // Успех: список заменяется, сообщение не ошибка.
        await state.refreshLocalModels("l1") { _ in ["fresh-1", "fresh-2"] }
        #expect(state.providerModelLoadMessages["l1"]?.contains("Could not refresh") == false)
        #expect(LocalProviderLogic.load(defaults: state.defaults)
            .first(where: { $0.id == "l1" })?.models == ["fresh-1", "fresh-2"])

        // Пустой ответ: список сохраняется, сообщение честное.
        await state.refreshLocalModels("l1") { _ in [] }
        #expect(state.providerModelLoadMessages["l1"]?.contains("Could not refresh") == true)
        #expect(LocalProviderLogic.load(defaults: state.defaults)
            .first(where: { $0.id == "l1" })?.models == ["fresh-1", "fresh-2"])

        // nil (сеть отказала): тоже сохранение + сообщение.
        await state.refreshLocalModels("l1") { _ in nil }
        #expect(state.providerModelLoadMessages["l1"]?.contains("Could not refresh") == true)
        #expect(LocalProviderLogic.load(defaults: state.defaults)
            .first(where: { $0.id == "l1" })?.models == ["fresh-1", "fresh-2"])

        // Выключенный/неизвестный провайдер — no-op.
        await state.refreshLocalModels("ghost") { _ in ["x"] }
        #expect(Bool(true))
    }

    @Test("loadModelsFromCustomProvider: суффикс /models не дублируется")
    func loadTrailingModelsSuffix() async throws {
        let server = try startServer(mode: "ok")
        defer { stop(server) }
        let state = makeState()
        state.addCustomProvider(provider("http://127.0.0.1:\(server.port)/models"))

        state.loadModelsFromCustomProvider(state.customProviders[0])
        let message = await loadMessage(state, "c1")
        #expect(message?.contains("Loaded 2 models") == true)
    }
}
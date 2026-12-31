import Foundation
import Testing
import CoreGraphics
@testable import myCoder
import MyCoderTestSupport

/// Регрессия пустого CHROMECAST (owner report 2026-12-15: превью чёрное,
/// панель «Local file» пустая, «вроде работает, но не работает»).
///
/// Причины, которые закрывают эти тесты:
/// - скриншот каста не создавал вкладку: после перезапуска движка (или до
///   первой навигации) каждый кадр получал `400 {"error":"no_tab"}`, и цикл
///   молча крутил отказ вечно;
/// - мост держал старый токен: перезапущенный движок писал в профиль новый,
///   а мост получал `401` на каждый запрос до перезапуска приложения;
/// - ошибки снимков глотались `try?` — ни на экране, ни в логе причины не было;
/// - превью рисовало `BrowserCastView` без подписки на кадры.
///
/// Входы: python3-сервер контракта AntiBrowser на 127.0.0.1 (случайный порт)
/// с состоянием вкладок; временный профиль с токеном.
/// Выходы: проверенное восстановление вкладки/токена, разбор ошибок API,
/// правила паузы и логирования каста, подписка превью на кадры.
@MainActor
@Suite("CHROMECAST — восстановление вкладки, токена и видимые ошибки", .serialized)
struct ChromecastRecoveryTests {

    private final class FakeBootstrap: EngineBootstrapping {
        var isReady = true
        private(set) var startCalls = 0
        func start() async { startCalls += 1 }
    }

    private struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    /// Навигация сама открывает вкладку; снимок без вкладки моделирует
    /// явный ответ совместимого API для неизвестного `tab_key` отвечает `400 no_tab`. `POST /admin/drop`
    /// стирает вкладки (перезапуск движка), `GET /calls` отдаёт журнал.
    private let serverScript = """
    import json, sys
    from http.server import BaseHTTPRequestHandler, HTTPServer

    MODE = sys.argv[2] if len(sys.argv) > 2 else "ok"
    TOKEN = "new-token"
    TABS = {}
    CALLS = []

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _s(self, code, payload):
            b = json.dumps(payload).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)

        def do_GET(self):
            if self.path == "/calls":
                return self._s(200, {"calls": CALLS})
            return self._s(200, {"ok": True})

        def do_POST(self):
            length = int(self.headers.get("Content-Length", 0))
            raw = self.rfile.read(length) or b"{}"
            try:
                body = json.loads(raw)
            except Exception:
                body = {}
            path = self.path
            if path == "/admin/drop":
                TABS.clear()
                return self._s(200, {"ok": True})
            token = self.headers.get("X-AntiBrowser-Token", "")
            CALLS.append({"path": path, "url": body.get("url"), "token": token})
            if MODE == "token-rotate" and token != TOKEN:
                return self._s(401, {"error": {"code": "unauthorized", "message": "bad token"}})
            key = body.get("tab_key")
            if path == "/tabs":
                TABS[key] = body.get("url") or "about:blank"
                return self._s(200, {"ok": True})
            if path.startswith("/page/"):
                if MODE == "bad-request":
                    return self._s(400, {"error": "bad_request"})
                if path == "/page/navigate":
                    TABS[key] = body.get("url")
                    return self._s(200, {"ok": True})
                if key not in TABS:
                    return self._s(400, {"error": "no_tab"})
                if path == "/page/state":
                    return self._s(200, {"url": TABS[key], "ready": "complete"})
                if path == "/page/screenshot":
                    return self._s(200, {"data": "QUJD", "css_width": 800, "css_height": 600})
            return self._s(404, {"error": {"message": "not found"}})

    server = HTTPServer(("127.0.0.1", 0), H)
    with open(sys.argv[1], "w") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()

    """

    /// - Input: режим сервера (`ok`, `token-rotate`, `bad-request`).
    /// - Output: запущенный сервер с его портом и каталогом.
    /// - What: пишет скрипт во временный каталог и ждёт объявления порта.
    /// - Dependencies: `/usr/bin/python3`.
    private func startServer(mode: String = "ok") throws -> Server {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-cast-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let portFile = directory.appendingPathComponent("port.txt")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, portFile.path, mode]
        try process.run()

        var port = 0
        for _ in 0..<200 where port == 0 {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                port = parsed
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        guard port != 0 else {
            process.terminate()
            process.waitUntilExit()
            throw CastTestError.portNotAnnounced
        }
        return Server(process: process, port: port, directory: directory)
    }

    private enum CastTestError: Error { case portNotAnnounced, badCallLog }

    /// - Input: сервер.
    /// - Output: нет.
    /// - What: гасит процесс и удаляет каталог.
    /// - Dependencies: нет.
    private func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    /// - Input: сервер и путь служебной ручки.
    /// - Output: ответ словарём.
    /// - What: прямой запрос к фейковому движку мимо моста.
    /// - Dependencies: `URLSession`.
    private func admin(_ server: Server, _ path: String, method: String) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)\(path)")!)
        request.httpMethod = method
        if method == "POST" { request.httpBody = Data("{}".utf8) }
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CastTestError.badCallLog
        }
        return json
    }

    /// - Input: сервер.
    /// - Output: журнал вызовов (путь, url, токен).
    /// - What: читает `GET /calls`.
    /// - Dependencies: `admin`.
    private func calls(_ server: Server) async throws -> [[String: Any]] {
        (try await admin(server, "/calls", method: "GET")["calls"] as? [[String: Any]]) ?? []
    }

    /// - Input: токен для `Local State`.
    /// - Output: каталог временного профиля.
    /// - What: профиль в формате движка (`antibrowser.agent_api.token`).
    /// - Dependencies: нет.
    private func writeProfile(token: String, to dir: URL? = nil) throws -> URL {
        let dir = dir ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-cast-profile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = #"{"antibrowser": {"agent_api": {"token": "\#(token)"}}}"#
        try json.write(to: dir.appendingPathComponent("Local State"), atomically: true, encoding: .utf8)
        return dir
    }

    // MARK: - вкладка

    @Test("Скриншот без вкладки: мост создаёт вкладку и отдаёт кадр")
    func screenshotCreatesMissingTab() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "local-file|p|c",
                                                 apiPort: server.port, profileDir: nil)

        let frame = try await bridge.screenshotFrame()

        #expect(frame.data == Data("ABC".utf8))
        #expect(frame.cssSize == CGSize(width: 800, height: 600))
        let paths = try await calls(server).compactMap { $0["path"] as? String }
        #expect(paths == ["/page/screenshot", "/tabs", "/page/screenshot"])
    }

    @Test("Перезапуск движка: вкладка возвращается на последний адрес")
    func tabRecreatedAtLastURLAfterEngineRestart() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "local-file|p|c",
                                                 apiPort: server.port, profileDir: nil)
        let file = "file:///tmp/aquarium_standalone.html"
        try await bridge.navigate(to: file)
        _ = try await admin(server, "/admin/drop", method: "POST")

        _ = try await bridge.screenshotFrame()

        let log = try await calls(server)
        let tabCalls = log.filter { ($0["path"] as? String) == "/tabs" }
        #expect(tabCalls.count == 1)
        #expect(tabCalls.first?["url"] as? String == file)
        #expect(log.compactMap { $0["path"] as? String } ==
                ["/page/navigate", "/page/state", "/page/screenshot", "/tabs", "/page/screenshot"])
    }

    @Test("Отказ 400 без no_tab не повторяется и не создаёт вкладку")
    func otherBadRequestIsNotRetried() async throws {
        let server = try startServer(mode: "bad-request")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1",
                                                 apiPort: server.port, profileDir: nil)
        do {
            _ = try await bridge.screenshotFrame()
            Issue.record("ожидалась ошибка 400")
        } catch {
            #expect((error as NSError).code == 11)
            #expect(error.localizedDescription == "API 400: bad_request")
            #expect(AntiBrowserAutomationBridge.apiFailure(of: error)?.engineCode == "bad_request")
        }
        let paths = try await calls(server).compactMap { $0["path"] as? String }
        #expect(paths == ["/page/screenshot"])
    }

    // MARK: - токен

    @Test("Движок сменил токен: мост перечитывает профиль и повторяет запрос")
    func rotatedTokenIsReloaded() async throws {
        let server = try startServer(mode: "token-rotate")
        defer { stop(server) }
        let profile = try writeProfile(token: "old-token")
        defer { try? FileManager.default.removeItem(at: profile) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1",
                                                 apiPort: server.port, profileDir: profile)
        let bootstrap = FakeBootstrap()
        bridge.engineBootstrap = bootstrap
        _ = try writeProfile(token: "new-token", to: profile)

        try await bridge.navigate(to: "https://kimi.moonshot.cn/")

        let tokens = try await calls(server).compactMap { $0["token"] as? String }
        #expect(tokens.first == "old-token")
        #expect(tokens.dropFirst().allSatisfy { $0 == "new-token" })
        #expect(bootstrap.startCalls == 0)
    }

    // MARK: - разбор ошибок

    @Test("AntiBrowserAPIFailure: строка, словарь, сырое тело")
    func failureParsing() {
        let noTab = AntiBrowserAPIFailure(status: 400, body: Data(#"{"error":"no_tab"}"#.utf8))
        #expect(noTab.engineCode == "no_tab")
        #expect(noTab.description == "API 400: no_tab")
        #expect(noTab.isMissingTab)
        #expect(!noTab.isUnauthorized)

        let dict = AntiBrowserAPIFailure(
            status: 401, body: Data(#"{"error":{"code":"unauthorized","message":"bad token"}}"#.utf8))
        #expect(dict.engineCode == "unauthorized")
        #expect(dict.message == "bad token")
        #expect(dict.isUnauthorized)
        #expect(!dict.isMissingTab)

        let raw = AntiBrowserAPIFailure(status: 500, body: Data(#"{"error": {}}"#.utf8))
        #expect(raw.engineCode == nil)
        #expect(raw.message == #"{"error": {}}"#)

        let binary = AntiBrowserAPIFailure(status: 500, body: Data([0xFF, 0xFE]))
        #expect(binary.description == "API 500: ")

        let serverNoTab = AntiBrowserAPIFailure(status: 500, body: Data(#"{"error":"no_tab"}"#.utf8))
        #expect(!serverNoTab.isMissingTab, "только 400/404 значат «вкладки нет»")
        #expect(AntiBrowserAPIFailure(status: 403, body: Data()).isUnauthorized)
    }

    // MARK: - правила цикла каста

    @Test("Пауза каста: 3 кадра/с при успехе, растёт при ошибках до 3 с")
    func frameDelayBacksOff() {
        #expect(WebBrowserCastLogic.frameDelayNanoseconds(consecutiveFailures: 0) == 300_000_000)
        #expect(WebBrowserCastLogic.frameDelayNanoseconds(consecutiveFailures: 1) == 600_000_000)
        #expect(WebBrowserCastLogic.frameDelayNanoseconds(consecutiveFailures: 2) == 1_200_000_000)
        #expect(WebBrowserCastLogic.frameDelayNanoseconds(consecutiveFailures: 3) == 2_400_000_000)
        #expect(WebBrowserCastLogic.frameDelayNanoseconds(consecutiveFailures: 4) == 3_000_000_000)
        #expect(WebBrowserCastLogic.frameDelayNanoseconds(consecutiveFailures: 500) == 3_000_000_000)
    }

    @Test("Лог каста: новая причина и каждый сотый повтор")
    func failureLogThrottle() {
        #expect(WebBrowserCastLogic.shouldLogFailure(lastLogged: nil, current: "API 400: no_tab",
                                                     consecutiveFailures: 1))
        #expect(!WebBrowserCastLogic.shouldLogFailure(lastLogged: "API 400: no_tab",
                                                      current: "API 400: no_tab",
                                                      consecutiveFailures: 2))
        #expect(WebBrowserCastLogic.shouldLogFailure(lastLogged: "API 400: no_tab",
                                                     current: "API 401: bad token",
                                                     consecutiveFailures: 3))
        #expect(WebBrowserCastLogic.shouldLogFailure(lastLogged: "API 400: no_tab",
                                                     current: "API 400: no_tab",
                                                     consecutiveFailures: 100))
    }

    // MARK: - подписка на кадры

    @Test("Превью CHROMECAST подписано на кадры, ошибки видны")
    func thumbnailObservesFrames() throws {
        let section = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Components/ChromecastSection.swift")
        #expect(section.contains("ObservedBrowserCastView(screencast: screencast, bridge: bridge,"))
        #expect(!section.contains("BrowserCastView(screencast: screencast, bridge: bridge)\n"))
        let controller = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Components/ScreencastController.swift")
        #expect(!controller.contains("try? await bridge.screenshotFrame()"))
        #expect(controller.contains("@Published package private(set) var failure: String?"))
    }
}

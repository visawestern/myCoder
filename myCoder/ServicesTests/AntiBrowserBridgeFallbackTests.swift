import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Крайние случаи `AntiBrowserAutomationBridge`: урезанные и битые ответы
/// движка, fallback-значения (`?? ""`, `?? false`, `?? []`), ошибки API,
/// повторные попытки ввода, таймаут навигации и guard'ы кликов/скриншота.
///
/// Входы: python3-сервер на 127.0.0.1 с режимами fallback/nav-timeout/
/// token-required и профиль с (не)валидным `Local State`.
/// Выходы: возвращённые fallback-значения и точные NSError-коды.
/// Зависимости: только Foundation; production-код не меняется.
@MainActor
@Suite("AntiBrowserAutomationBridge — fallback и ошибки", .serialized)
struct AntiBrowserBridgeFallbackTests {

    private final class FakeBootstrap: EngineBootstrapping {
        var isReady = true
        func start() async {}
    }

    private struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    private let serverScript = """
    import json, sys
    from http.server import BaseHTTPRequestHandler, HTTPServer

    MODE = sys.argv[2] if len(sys.argv) > 2 else "fallback"
    TOKEN = "test-token"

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

        def _raw(self, code, data):
            self.send_response(code)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self):
            length = int(self.headers.get("Content-Length", 0))
            raw = self.rfile.read(length) or b"{}"
            try:
                body = json.loads(raw)
            except Exception:
                body = {}
            path = self.path
            if MODE == "token-required" and self.headers.get("X-AntiBrowser-Token") != TOKEN:
                return self._s(401, {"error": {"message": "unauthorized"}})
            if path == "/tabs":
                return self._s(200, {"ok": True})
            if path == "/page/navigate":
                return self._s(200, {"ok": True})
            if path == "/page/evaluate":
                script = body.get("script", "")
                if "boom-script" in script:
                    return self._s(200, {"error": "boom"})
                if "missing-rect" in script:
                    return self._s(200, {"result": None})
                if "el.tagName === 'TEXTAREA'" in script:
                    return self._s(200, {"result": "not-a-bool"})
                if "el.innerText : ''" in script:
                    return self._s(200, {"result": 42})
                if "el.innerHTML || '').length + ':' + nodes" in script:
                    return self._s(200, {"result": ["x"]})
                if "!!el && el.getClientRects().length > 0" in script:
                    return self._s(200, {"result": "yes"})
                if "sourceSelector: s" in script:
                    return self._s(200, {"result": [{"label": "V"}]})
                if "querySelectorAll" in script and "label" in script:
                    return self._s(200, {"result": [{"label": "A"}]})
                if "querySelectorAll" in script and "innerText" in script:
                    return self._s(200, {"result": "nope"})
                if "const bytes = Uint8Array.from(atob(" in script:
                    return self._s(200, {"result": "not-bool"})
                if "kind: 'ok'" in script:
                    if "nil-result" in script:
                        return self._s(200, {"result": None})
                    if "no-coords" in script:
                        return self._s(200, {"result": {"kind": "ok"}})
                    return self._s(200, {"result": {"kind": "ok", "x": 1, "y": 2}})
                if ").trim() ===" in script:
                    return self._s(200, {"result": None})
                if "norm = s =>" in script:
                    return self._s(200, {"result": None})
                if "r.width <= 0" in script:
                    return self._s(200, {"result": {"x": 10, "y": 20}})
                return self._s(200, {"result": None})
            if path == "/page/text":
                return self._s(200, {"ok": True})
            if path == "/page/state":
                if MODE == "nav-timeout":
                    return self._s(200, {"ready": "loading"})
                return self._s(200, {"ready": "complete"})
            if path == "/page/screenshot":
                return self._s(200, {"ok": True})
            if path == "/page/local-storage":
                return self._s(200, {"ok": True})
            if path == "/cookies/get":
                return self._s(200, {"cookies": [{"name": "n", "value": "v"}]})
            if path == "/cookies/set":
                return self._s(500, {"error": {}})
            if path == "/act/click":
                return self._s(200, {"ok": True})
            if path == "/act/key":
                return self._s(200, {"ok": True})
            if path == "/act/type":
                return self._s(200, {"ok": True})
            if path == "/act/scroll":
                return self._raw(500, b"\\xff\\xfe")
            return self._s(404, {"error": {"message": "not found"}})

        def do_GET(self):
            if self.path == "/tabs":
                return self._s(200, {"tabs": [{"key": "chat-1", "active": True}]})
            self._s(200, {"ok": True})

    server = HTTPServer(("127.0.0.1", 0), H)
    with open(sys.argv[1], "w") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()
    """

    private func startServer(mode: String = "fallback") throws -> Server {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-ab-fallback-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let portFile = directory.appendingPathComponent("port.txt")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, portFile.path, mode]
        let stderr = Pipe()
        process.standardError = stderr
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
            process.waitUntilExit()
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            print("SERVER STDERR:", String(data: data, encoding: .utf8) ?? "nil")
            throw FallbackTestError.portNotAnnounced
        }
        return Server(process: process, port: port, directory: directory)
    }

    private enum FallbackTestError: Error { case portNotAnnounced }

    private func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    private func makeProfile(token: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-ab-fb-profile-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: dir,
                                                withIntermediateDirectories: true)
        let state = dir.appendingPathComponent("Local State")
        let json: String
        if let token {
            json = "{\"antibrowser\": {\"agent_api\": {\"token\": \"\(token)\"}}}"
        } else {
            json = "{\"antibrowser\": {}}"
        }
        try json.write(to: state, atomically: true, encoding: .utf8)
        return dir
    }

    private func bridge(port: Int, tabKey: String = "chat-1") -> AntiBrowserAutomationBridge {
        let bridge = AntiBrowserAutomationBridge(tabKey: tabKey, apiPort: port,
                                                 profileDir: nil)
        bridge.engineBootstrap = FakeBootstrap()
        return bridge
    }

    private func errorCode(_ error: Error) -> Int {
        (error as NSError).code
    }

    // MARK: - fallback-значения чтений

    @Test("readText/fingerprint/exists/pageText/currentURL: fallback при чужих типах")
    func readFallbacks() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        #expect(try await bridge.readText(selector: ".x").isEmpty)
        #expect(try await bridge.responseFingerprint(selector: ".x").isEmpty)
        #expect(try await bridge.exists(selector: ".x") == false)
        #expect(try await bridge.pageText().isEmpty)
        #expect(try await bridge.currentURL().isEmpty)
    }

    @Test("cookies: отсутствующие domain/path/httpOnly/secure дают дефолты")
    func cookieFallbacks() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        let cookies = try await bridge.cookies()
        #expect(cookies.count == 1)
        #expect(cookies.first?.name == "n")
        #expect(cookies.first?.domain == "")
        #expect(cookies.first?.path == "/")
        #expect(cookies.first?.httpOnly == false)
        #expect(cookies.first?.secure == false)
        #expect(cookies.first?.expiresEpoch == nil)
    }

    @Test("readModelItems/Candidates: не-массив и отсутствующие поля")
    func modelFallbacks() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        #expect(try await bridge.readModelItems(modelItemSelector: "div.m").isEmpty)

        let candidates = try await bridge.readModelCandidates(
            modelItemSelector: "div.m")
        #expect(candidates.count == 1)
        #expect(candidates.first?.label == "A")
        #expect(candidates.first?.identity == "")
        #expect(candidates.first?.isVisible == false)
        #expect(candidates.first?.isSelectable == true)
        #expect(candidates.first?.isDisabled == false)
        #expect(candidates.first?.isLeaf == true)
        #expect(candidates.first?.sourceSelector == "div.m")
        #expect(candidates.first?.fullText == nil)

        let visible = try await bridge.readVisibleModelCandidates()
        #expect(visible.count == 1)
        #expect(visible.first?.label == "V")
        #expect(visible.first?.identity == "")
        #expect(visible.first?.sourceSelector == "")
        #expect(visible.first?.fullText == nil)
    }

    @Test("attachImageToComposer: не-bool → false")
    func attachFallback() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        let attached = try await bridge.attachImageToComposer(
            data: Data([0x89, 0x50]), mime: "image/png")
        #expect(attached == false)
    }

    // MARK: - ошибки evaluate/кликов/скриншота

    @Test("evaluateJS: ошибка без message → «исключение»")
    func evaluateErrorFallback() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            _ = try await bridge.evaluateJS("boom-script")
            Issue.record("ожидалась ошибка JS")
        } catch {
            #expect(errorCode(error) == 5)
            #expect((error as NSError).localizedDescription.contains("исключение"))
        }
    }

    @Test("click: nil-результат и ok без координат → ошибка 12")
    func clickGuards() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            try await bridge.click(selector: "nil-result")
            Issue.record("ожидалась ошибка отсутствия элемента")
        } catch {
            #expect(errorCode(error) == 12)
        }
        do {
            try await bridge.click(selector: "no-coords")
            Issue.record("ожидалась ошибка координат")
        } catch {
            #expect(errorCode(error) == 12)
        }
    }

    @Test("clickByText/clickVisibleTextExact: nil-результат → false")
    func textClickFallbacks() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        #expect(try await bridge.clickByText(selector: ".x", text: "нет") == false)
        #expect(try await bridge.clickVisibleTextExact(selector: ".x",
                                                       text: "нет") == false)
    }

    @Test("rect: элемент не найден → ошибка 12 до ввода")
    func rectMissing() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            try await bridge.typeText("x", into: "missing-rect",
                                      humanized: false, pressEnter: false)
            Issue.record("ожидалась ошибка отсутствия элемента")
        } catch {
            #expect(errorCode(error) == 12)
        }
    }

    @Test("typeText: три неудачные проверки → ошибка 14")
    func typeTextRetryFails() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            try await bridge.typeText("x", into: "textarea#prompt",
                                      humanized: false, pressEnter: false)
            Issue.record("ожидалась ошибка доставки текста")
        } catch {
            #expect(errorCode(error) == 14)
        }
    }

    @Test("screenshotFrame: ответ без data → ошибка 20")
    func screenshotGuard() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            _ = try await bridge.screenshotFrame()
            Issue.record("ожидалась ошибка скриншота")
        } catch {
            #expect(errorCode(error) == 20)
        }
    }

    // MARK: - ошибки REST

    @Test("setCookies: JSON-ошибка без message → текст тела в сообщении")
    func requestErrorWithJSONBody() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            try await bridge.setCookies([])
            Issue.record("ожидалась ошибка API")
        } catch {
            #expect(errorCode(error) == 11)
            #expect((error as NSError).localizedDescription.contains("API 500"))
            #expect((error as NSError).localizedDescription.contains("error"))
        }
    }

    @Test("scrollBy: не-UTF8 тело ошибки → пустое сообщение")
    func requestErrorWithInvalidUTF8() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            try await bridge.scrollBy(dx: 0, dy: 1)
            Issue.record("ожидалась ошибка API")
        } catch {
            #expect(errorCode(error) == 11)
            #expect((error as NSError).localizedDescription == "API 500: ")
        }
    }

    @Test("navigate: страница не готова → таймаут навигации")
    func navigationTimeout() async throws {
        let server = try startServer(mode: "nav-timeout")
        defer { stop(server) }
        let bridge = bridge(port: server.port)

        do {
            try await bridge.navigate(to: "https://kimi.moonshot.cn/")
            Issue.record("ожидался таймаут навигации")
        } catch {
            #expect(errorCode(error) == 13)
            #expect((error as NSError).localizedDescription.contains("Таймаут"))
        }
    }

    // MARK: - токен

    @Test("readToken: профиль без токена → пустой заголовок и 401")
    func invalidProfileToken() async throws {
        let server = try startServer(mode: "token-required")
        defer { stop(server) }
        let profileDir = try makeProfile(token: nil)
        defer { try? FileManager.default.removeItem(at: profileDir) }

        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: profileDir)
        bridge.engineBootstrap = FakeBootstrap()

        do {
            try await bridge.navigate(to: "https://kimi.moonshot.cn/")
            Issue.record("ожидалась ошибка 401")
        } catch {
            #expect(errorCode(error) == 11)
            #expect((error as NSError).localizedDescription.contains("unauthorized"))
        }
    }

    @Test("readToken: валидный профиль проходит token-required сервер")
    func validProfileToken() async throws {
        let server = try startServer(mode: "token-required")
        defer { stop(server) }
        let profileDir = try makeProfile(token: "test-token")
        defer { try? FileManager.default.removeItem(at: profileDir) }

        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: profileDir)
        bridge.engineBootstrap = FakeBootstrap()

        try await bridge.navigate(to: "https://kimi.moonshot.cn/")
    }
}

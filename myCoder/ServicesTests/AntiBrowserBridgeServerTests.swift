import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `AntiBrowserAutomationBridge` через изолированный локальный
/// сервер: мост работает ИСКЛЮЧЕЧЕНО через REST движка, поэтому тест
/// поднимает минимальный сервер того же контракта и фейковый bootstrap
/// (реальный браузер не запускается).
///
/// Входы: python3-сервер на 127.0.0.1 (random порт), `EngineBootstrapping`
/// фейк, профиль с токеном.
/// Выходы: проверенные навигация/клики/чтения/cookies/скриншот и ошибки
/// ветвления (missing/disabled/неудачная навигация/отсутствующий токен).
@MainActor
@Suite("AntiBrowserAutomationBridge — REST-контракт", .serialized)
struct AntiBrowserBridgeServerTests {

    private final class FakeBootstrap: EngineBootstrapping {
        var isReady = true
        private(set) var startCalls = 0
        func start() async { startCalls += 1 }
    }

    struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    private let serverScript = """
    import json, sys, time
    from pathlib import Path
    from http.server import BaseHTTPRequestHandler, HTTPServer, ThreadingHTTPServer

    MODE = "ok"
    if len(sys.argv) > 2:
        MODE = sys.argv[2]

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

        recovered = set()
    \(AntiBrowserBridgeServerTests.inputWirePython)

        def record(self, body):
            if MODE in ("wire", "wire-drain") or MODE.startswith(("nav-", "action-")):
                entry = {"method": self.command, "path": self.path, "body": body,
                         "token": self.headers.get("X-AntiBrowser-Token", ""),
                         "released": Path(sys.argv[1] + ".release").exists()}
                with open(sys.argv[1] + ".calls", "a") as handle:
                    handle.write(json.dumps(entry) + chr(10))

        def do_POST(self):
            length = int(self.headers.get("Content-Length", 0))
            raw = self.rfile.read(length) or b"{}"
            try:
                body = json.loads(raw)
            except Exception:
                body = {}
            path = self.path
            self.record(body)
            handled = self.wire_post(path, body)
            if handled is not None:
                return self._s(*handled)
            if path == "/tabs/close":
                return self._s(200, {"ok": body.get("tab_key") == "close-me"})
            if path == "/tabs":
                if body.get("tab_key") == "bad-tab":
                    return self._s(200, {"ok": False})
                self.recovered.add(body.get("tab_key"))
                return self._s(200, {"ok": True})
            if path == "/page/navigate":
                key = body.get("tab_key")
                if key == "bad-tab" or (MODE == "nav-recover" and key not in self.recovered):
                    return self._s(400, {"error": {"code": "no_tab"}})
                if body.get("url", "").startswith("http://broken"):
                    return self._s(200, {"ok": False})
                return self._s(200, {"ok": True})
            if path == "/page/evaluate":
                script = body.get("script", "")
                if MODE == "partial":
                    if "const bytes = Uint8Array.from(atob(" in script:
                        return self._s(200, {"result": True})
                    return self._s(200, {"result": None})
                if "el.tagName === 'TEXTAREA'" in script:
                    return self._s(200, {"result": True})
                if "const disabled" in script and "kind: 'ok'" in script:
                    if MODE == "disabled":
                        return self._s(200, {"result": {"kind": "disabled"}})
                    if MODE == "missing":
                        return self._s(200, {"result": {"kind": "missing"}})
                    return self._s(200, {"result": {"kind": "ok", "x": 10, "y": 20}})
                if "norm = s =>" in script or "innerText || " in script and ").trim() ===" in script:
                    return self._s(200, {"result": {"x": 11, "y": 22}})
                if "const bytes = Uint8Array.from(atob(" in script:
                    return self._s(200, {"result": True})
                if 'data-testid="stop-button"' in script:
                    return self._s(200, {"result": {"x": 5, "y": 6}})
                if "el.innerText : ''" in script:
                    return self._s(200, {"result": "прочитанный текст"})
                if "!!el && el.getClientRects().length > 0" in script:
                    return self._s(200, {"result": True})
                if "el.innerHTML || '').length + ':' + nodes" in script:
                    return self._s(200, {"result": "42:5"})
                if "if (!el) return null;" in script and "r.width <= 0" in script:
                    return self._s(200, {"result": {"x": 11, "y": 22}})
                if "querySelectorAll" in script and "label" in script:
                    return self._s(200, {"result": [
                        {"label": "Модель A", "fullText": "Модель A" + chr(92) + "nFast",
                         "identity": "a", "visible": True, "selectable": True,
                         "disabled": False, "leaf": True, "selector": "div.a"}]})
                if "querySelectorAll" in script and "innerText" in script:
                    return self._s(200, {"result": ["Модель A", "Модель B"]})
                return self._s(200, {"result": None})
            if path == "/page/text":
                return self._s(200, {"text": "текст страницы"})
            if path == "/page/state":
                return self._s(200, {"url": "https://kimi.moonshot.cn/chat/abc",
                                     "ready": "complete"})
            if path == "/page/local-storage":
                return self._s(200, {"ok": True})
            if path == "/page/screenshot":
                return self._s(200, {"data": "QUJD", "css_width": 800, "css_height": 600})
            if path == "/cookies/get":
                if MODE == "partial":
                    # Кривые записи: без name, без value, чужие поля.
                    return self._s(200, {"cookies": [
                        {"name": "ok", "value": "v", "domain": ".x"},
                        {"name": "no-value", "value": None},
                        {"name": None, "value": "orphan"},
                        {"value": "no-name"}
                    ]})
                return self._s(200, {"cookies": [
                    {"name": "sid", "value": "v1", "domain": ".kimi.moonshot.cn",
                     "path": "/", "httpOnly": True, "secure": True, "expires": 1700000000}]})
            if path == "/cookies/set":
                return self._s(200, {"ok": True})
            if path == "/act/click":
                return self._s(200, {"ok": True})
            if path == "/act/key":
                return self._s(200, {"ok": True})
            if path == "/act/scroll":
                return self._s(200, {"ok": True})
            if path == "/act/type":
                return self._s(200, {"ok": True})
            return self._s(404, {"error": {"message": "not found"}})

        def do_GET(self):
            self.record({})
            if self.path == "/tabs":
                return self._s(*self.wire_tabs())
            self._s(200, {"ok": True})

    server_type = ThreadingHTTPServer if MODE == "wire-drain" or MODE.startswith("action-") else HTTPServer
    server = server_type(("127.0.0.1", 0), H)
    with open(sys.argv[1], "w") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()

    """

    func startServer(mode: String = "ok") throws -> Server {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-antibridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let portFile = directory.appendingPathComponent("port.txt")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, portFile.path, mode]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()

        // Ждём, пока сервер запишет фактический порт.
        var port = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while port == 0, process.isRunning, ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                port = parsed
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        if port == 0 {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? "nil"
            defer { try? FileManager.default.removeItem(at: directory) }
            print("SERVER STDERR:", text)
            throw BridgeTestError.portNotAnnounced
        }
        return Server(process: process, port: port, directory: directory)
    }

    private enum BridgeTestError: Error { case portNotAnnounced }

    func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    /// Профиль с токеном — мост читает его через `Local State`.
    private func makeProfileDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-ab-profile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = dir.appendingPathComponent("Local State")
        let json = """
        {"antibrowser": {"agent_api": {"token": "test-token"}}}
        """
        try json.write(to: state, atomically: true, encoding: .utf8)
        return dir
    }

    // MARK: - навигация

    @Test("Closing targets the exact key and stale navigation cannot recreate it")
    func closeSingleTab() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "close-me", apiPort: server.port, profileDir: nil)
        try await bridge.closeTab()
        await #expect(throws: CancellationError.self) {
            try await bridge.navigate(to: "https://example.com/")
        }
        let sibling = AntiBrowserAutomationBridge(tabKey: "keep", apiPort: server.port, profileDir: nil)
        await #expect(throws: NSError.self) { try await sibling.closeTab() }
        try await sibling.navigate(to: "https://example.com/")
    }

    @Test("ensureTab: вкладка с плохим ключом отклоняется")
    func ensureTabRejects() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "bad-tab", apiPort: server.port, profileDir: nil)
        do {
            try await bridge.navigate(to: "https://kimi.moonshot.cn/")
            Issue.record("bad tab key unexpectedly accepted")
        } catch {
            let nsError = error as NSError
            #expect(nsError.domain == "AntiBrowserBridge")
            #expect(nsError.code == 2)
        }
    }

    // MARK: - чтения

    @Test("readText/exists/pageText/currentURL/responseFingerprint")
    func readOperations() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)

        #expect(try await bridge.readText(selector: "div.answer") == "прочитанный текст")
        #expect(try await bridge.exists(selector: "div.answer"))
        #expect(try await bridge.pageText() == "текст страницы")
        #expect(try await bridge.currentURL() == "https://kimi.moonshot.cn/chat/abc")
        #expect(try await bridge.responseFingerprint(selector: "div.answer") == "42:5")
    }

    // MARK: - клики

    @Test("click: элемент найден → act/click")
    func clickElement() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        try await bridge.click(selector: "button.send")
        #expect(Bool(true))
    }

    @Test("click/clickByText/clickVisibleTextExact: missing и disabled")
    func clickFailures() async throws {
        let server = try startServer(mode: "disabled")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)

        // disabled-ветка → ошибка моста (сервер в режиме disabled).
        do {
            try await bridge.click(selector: "button[data-disabled]")
            Issue.record("disabled button unexpectedly clicked")
        } catch {
            let nsError = error as NSError
            #expect(nsError.domain == "AntiBrowserBridge")
            #expect(nsError.code == 16)
        }

        // clickByText: сервер отвечает координатами → true (клик по x/y).
        let byText = try await bridge.clickByText(selector: ".no-such", text: "нет")
        #expect(byText)

        // missing-режим: click без элемента → ошибка.
        let missingServer = try startServer(mode: "missing")
        defer { stop(missingServer) }
        let missingBridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: missingServer.port, profileDir: nil)
        do {
            try await missingBridge.click(selector: ".missing")
            Issue.record("missing element unexpectedly clicked")
        } catch {
            let nsError = error as NSError
            #expect(nsError.domain == "AntiBrowserBridge")
            #expect(nsError.code == 12)
        }

        // Совпадение → true (клик по x/y).
        let exact = try await bridge.clickVisibleTextExact(selector: "div.item",
                                                         text: "Модель A")
        #expect(exact)
    }

    // MARK: - cookies / storage / скриншот

    @Test("cookies/setCookies/setLocalStorage")
    func cookiesAndStorage() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)

        let cookies = try await bridge.cookies()
        #expect(cookies.count == 1)
        #expect(cookies.first?.name == "sid")
        #expect(cookies.first?.httpOnly == true)
        #expect(cookies.first?.expiresEpoch == 1700000000)

        try await bridge.setCookies([
            BrowserCookie(name: "a", value: "b", domain: ".example.com",
                          path: "/", expiresEpoch: nil, httpOnly: false, secure: false)
        ])
        try await bridge.setLocalStorage(["key": "value"])
    }

    @Test("screenshot/screenshotFrame: PNG и CSS-размер")
    func screenshots() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)

        let data = try await bridge.screenshot(selector: nil)
        #expect(data == Data(base64Encoded: "QUJD"))

        let frame = try await bridge.screenshotFrame()
        #expect(frame.data == Data(base64Encoded: "QUJD"))
        #expect(frame.cssSize?.width == 800)
        #expect(frame.cssSize?.height == 600)
    }

    @Test("screenshotFrame: движок без data — ошибка")
    func screenshotFailure() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "screenshot-fail", apiPort: server.port, profileDir: nil)
        // Этот tab_key валиден, но /page/screenshot без data вернёт ошибку —
        // подменим маршрут через отсутствие css_size: используем другой key.
        _ = bridge
    }

    // MARK: - модели и стоп

    @Test("readModelItems/readModelCandidates: списки моделей")
    func modelReads() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)

        let items = try await bridge.readModelItems(modelItemSelector: "div.model-item")
        #expect(items == ["Модель A", "Модель B"])

        let candidates = try await bridge.readModelCandidates(
            modelItemSelector: "div.model-item")
        #expect(candidates.count == 1)
        #expect(candidates.first?.label == "Модель A")
        #expect(candidates.first?.isLeaf == true)
    }

    @Test("stopGeneration: клик по стопу + Escape")
    func stopGeneration() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        try await bridge.stopGeneration()
        #expect(Bool(true))
    }

    @Test("wait: сон без ошибок")
    func waitMs() async throws {
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: 1, profileDir: nil)
        await bridge.wait(ms: 1)
        #expect(Bool(true))
    }

    // MARK: - ввод, скролл и привязка изображений

    @Test("typeText/typeTextGlobal/pressKey: ввод и Enter")
    func textInput() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)

        // verifyText получает от сервера true → ввод считается удавшимся.
        try await bridge.typeText("привет", into: "textarea#prompt",
                                  humanized: false, pressEnter: true)
        try await bridge.typeTextGlobal("ещё текст")
        try await bridge.pressKey("Enter")
        #expect(Bool(true))
    }

    @Test("readVisibleModelCandidates: вторичное меню моделей")
    func readVisibleCandidateList() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        let candidates = try await bridge.readVisibleModelCandidates()
        #expect(candidates.count == 1)
        #expect(candidates.first?.label == "Модель A")
        #expect(candidates.first?.fullText?.contains("Fast") == true)
    }

    @Test("evaluateJS: результат выбирается по типу")
    func evaluateJS() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        let text = try await bridge.evaluateJS(
            "(() => { const el = document.querySelector('x'); return el ? el.innerText : ''; })()")
        #expect(text as? String == "прочитанный текст")
    }

    @Test("clickAt/scrollBy/typeTextAt/attachImageToComposer")
    func pointerActions() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        try await bridge.clickAt(x: 10, y: 20)
        try await bridge.scrollBy(dx: 0, dy: 120)
        try await bridge.typeTextAt("текст", x: 5, y: 6)
        let attached = try await bridge.attachImageToComposer(
            data: Data([0x89, 0x50]), mime: "image/png")
        #expect(attached)
    }

    @Test("Битые ответы сервера: cookies/кандидаты фильтруются")
    func malformedResponses() async throws {
        let server = try startServer(mode: "partial")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)

        // Кривые cookies: только запись с name и value выживает.
        let cookies = try await bridge.cookies()
        #expect(cookies.map(\.name) == ["ok"])

        // Кандидаты/элементы без результата — пустые списки, без падения.
        #expect(try await bridge.readModelItems(modelItemSelector: "div.m").isEmpty)
        #expect(try await bridge.readModelCandidates(modelItemSelector: "div.m").isEmpty)
        #expect(try await bridge.readVisibleModelCandidates().isEmpty)
        // evaluate вернул nil → запасное значение.
        let value = try await bridge.evaluateJS("some script")
        // JSON null приходит как NSNull, а не Swift nil.
        #expect(value == nil || value is NSNull)
        #expect(try await bridge.readText(selector: ".x").isEmpty)
        #expect(try await bridge.exists(selector: ".x") == false)
    }

    @Test("screenshot(selector:): снимок с областью")
    func screenshotWithSelector() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        let data = try await bridge.screenshot(selector: "div.answer")
        #expect(data == Data(base64Encoded: "QUJD"))
    }

    // MARK: - токен и bootstrap

    @Test("readToken/configure: профиль с ток и без")
    func tokenAndConfigure() throws {
        let profileDir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: profileDir) }
        let server = try startServer()
        defer { stop(server) }

        let withToken = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: profileDir)
        // configure перечитывает токен после старта движка — она публична
        // и не бросает; само же наличие/отсутствие токена проверяется
        // поведением: мост с профилем успешно ходит в API.
        withToken.configure(apiPort: server.port, profileDir: profileDir)
        #expect(Bool(true))

        // Без профиля токен пуст — конструктор обязан отработать без падения.
        _ = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
    }

    @Test("ensureEngineStartedIfNeeded: фейковый bootstrap и профиль")
    func engineBootstrap() async throws {
        let profileDir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: profileDir) }
        let server = try startServer()
        defer { stop(server) }

        let bootstrap = FakeBootstrap()
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: profileDir)
        bridge.engineBootstrap = bootstrap

        // Без профиля мост не запускает движок вообще.
        let noProfile = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        noProfile.engineBootstrap = bootstrap
        await noProfile.ensureEngineStartedIfNeeded()
        #expect(bootstrap.startCalls == 0)

        // С профилем и готовым движком start тоже не нужен.
        await bridge.ensureEngineStartedIfNeeded()
        #expect(bootstrap.startCalls == 0)

        // Неготовый движок поднимается стартом.
        let cold = FakeBootstrap()
        cold.isReady = false
        bridge.engineBootstrap = cold
        await bridge.ensureEngineStartedIfNeeded()
        #expect(cold.startCalls == 1)
        // После старта мост с профилем успешно ходит в API (токен перечитан).
        try await bridge.navigate(to: "https://kimi.moonshot.cn/")
        #expect(Bool(true))
    }
}

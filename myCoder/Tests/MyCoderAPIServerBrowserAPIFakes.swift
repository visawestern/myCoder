import Foundation
import Darwin
import Testing
@testable import myCoder

/// Фейковый движок AntiBrowser для тестов HTTP-API `MyCoderAPIServer+Browser`:
/// python-сервер, говорящий на REST-протоколе моста (`/tabs`, `/page/<ручка>`,
/// `/cookies/get`), упакованный в `Chromium.app`, который `EngineLocator`
/// считает рабочей сборкой, а `EngineStatusCenter.start(config:)` — запускает.
///
/// Ответы сервера управляются через `POST /__set` (ключи `evaluate`, `text`,
/// `cookies`, `url`), поэтому каждый тест детерминированно задаёт, что
/// «вернёт страница». Входы: временный каталог, свободный порт. Выходы:
/// живой процесс-движок и конфиг для инъекции. Зависимости: python3, Darwin.
enum FakeAPIServerEngine {

    /// Python-источник сервера протокола AntiBrowser.
    static let serverSource = """
    import sys, json, time
    from http.server import BaseHTTPRequestHandler, HTTPServer

    PORT = int(sys.argv[1])
    STATE = {
        "evaluate": {"ok": True},
        "text": "Добро пожаловать в Kimi",
        "cookies": [{"name": "kimi-auth", "value": "t", "domain": ".moonshot.cn"}],
        "url": "https://kimi.moonshot.cn/chat",
    }

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass
        def _json(self, obj, code=200):
            b = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Length", str(len(b)))
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b)
        def do_GET(self):
            print("GET %s" % self.path, file=sys.stderr, flush=True)
            if self.path == "/version":
                self._json({"version": "1.0"})
            else:
                self._json({"error": "not found"}, 404)
        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            try:
                body = json.loads(self.rfile.read(n) or b"{}")
            except Exception:
                body = {}
            print("POST %s %s" % (self.path, json.dumps(body)[:300]), file=sys.stderr, flush=True)
            p = self.path
            if p == "/__set":
                STATE.update(body)
                self._json({"ok": True})
                return
            if p == "/tabs":
                self._json({"ok": True})
                return
            if p.startswith("/page/"):
                name = p[len("/page/"):]
                if name == "evaluate":
                    self._json({"result": self._result(body.get("script", ""))})
                    return
                if name == "text":
                    self._json({"text": STATE["text"]})
                    return
                if name == "state":
                    self._json({"url": STATE["url"], "ready": "complete"})
                    return
                self._json({"ok": True})
                return
            if p == "/cookies/get":
                self._json({"cookies": STATE["cookies"]})
                return
            self._json({"ok": True})

        # Диспатч по содержимому JS: разные ручки моста ждут разные формы.
        def _result(self, script):
            if "getClientRects" in script:
                return True
            if "popoverOpen" in script:
                return STATE.get("inspect", json.dumps(
                    {"url": STATE["url"], "title": "Kimi",
                     "modelItems": [], "popoverOpen": False}))
            if "effort" in script and "models" in script:
                return json.dumps({"models": [{"name": "k2", "desc": "fast",
                                               "checked": True}],
                                   "effort": "high"})
            if "label" in script and "querySelectorAll" in script:
                return [{"label": "k2", "fullText": "k2", "identity": "m1",
                         "isVisible": True, "isSelectable": True,
                         "isDisabled": False, "isLeaf": True,
                         "sourceSelector": "s"}]
            return STATE["evaluate"]

    DEADLINE = time.time() + 15
    while True:
        try:
            SRV = HTTPServer(("127.0.0.1", PORT), H)
            break
        except OSError:
            if time.time() > DEADLINE:
                raise
            time.sleep(0.05)
    SRV.serve_forever()
    """

    /// Собранный фейковый движок: песочница, .app, профиль, порт.
    struct Engine {
        let root: URL
        let app: URL
        let profile: URL
        let port: Int

        var config: BrowserProcess.Config {
            BrowserProcess.Config(profileDir: profile,
                                 apiPort: port,
                                 engine: AntiBrowserEngineInfo(
                                     appURL: app,
                                     binaryURL: app.appendingPathComponent("Contents/MacOS/Chromium"),
                                     version: "1.0"))
        }

        /// Меняет canned-ответы сервера (evaluate/text/cookies/url).
        func set(state: [String: Any]) {
            guard let url = URL(string: "http://127.0.0.1:\(port)/__set"),
                  let data = try? JSONSerialization.data(withJSONObject: state) else { return }
            let sem = DispatchSemaphore(value: 0)
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            URLSession.shared.dataTask(with: request) { _, _, _ in sem.signal() }.resume()
            _ = sem.wait(timeout: .now() + 2)
        }
    }

    /// Свободный порт: биндим на 0, забираем номер, закрываем.
    static func freePort() throws -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import socket
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        print(s.getsockname()[1])
        s.close()
        """]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        var waited = 0
        while kill(process.processIdentifier, 0) == 0, waited < 100 {
            Thread.sleep(forTimeInterval: 0.05)
            waited += 1
        }
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                          encoding: .utf8) ?? ""
        guard let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 0 else {
            throw FakeAPIEngineError.noPort
        }
        return port
    }

    private enum FakeAPIEngineError: Error { case noPort }

    /// Собирает фейковый движок: серверный скрипт, исполняемый Chromium,
    /// Info.plist (EngineLocator проверяет бинарь и версию), профиль.
    static func makeEngine() throws -> Engine {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-api-browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let server = root.appendingPathComponent("server.py")
        try serverSource.write(to: server, atomically: true, encoding: .utf8)
        let port = try freePort()
        let macos = root.appendingPathComponent("Chromium.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        let binary = macos.appendingPathComponent("Chromium")
        try "#!/bin/sh\nexec /usr/bin/python3 \"\(server.path)\" \(port)\n"
            .write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let plist = root.appendingPathComponent("Chromium.app/Contents/Info.plist")
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>CFBundleShortVersionString</key><string>1.0</string>
        </dict></plist>
        """.write(to: plist, atomically: true, encoding: .utf8)
        let profile = root.appendingPathComponent("profile", isDirectory: true)
        return Engine(root: root,
                      app: root.appendingPathComponent("Chromium.app"),
                      profile: profile, port: port)
    }
}

/// Асинхронный семафор на один «держатель» — сериализует движковые тесты
/// разных suite'ов без блокировки потоков (MainActor-тесты чередуются
/// только на await'ах, поэтому синхронный лок дал бы дедлок).
actor EngineHarnessSemaphore {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// - Input: нет.
    /// - Output: нет — возвращается, когда семафор свободен и захвачен.
    /// - What: первый захват — сразу, остальные ждут своей очереди.
    /// - Dependencies: нет.
    func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// - Input: нет.
    /// - Output: нет — семафор отпущен или передан следующему ожидающему.
    /// - What: парный к acquire; лишние release без захвата безвредны.
    /// - Dependencies: нет.
    func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Общий каркас suite: подъём/остановка фейкового движка, изоляция
/// UserDefaults и глобального `__myCoderAppState`.
@MainActor
struct BrowserAPIHarness {

    /// Глобальная сериализация движковых эпизодов между suite'ами:
    /// EngineStatusCenter/AntiBrowserTabManager — процессные синглтоны,
    /// параллельный старт/стоп чужой suite'ы уводил мосты в реальный
    /// Chromium или мёртвый порт (падения полного прогона 2026-12-05).
    static let engineLock = EngineHarnessSemaphore()

    /// - Input: нет.
    /// - Output: нет — движковый семафор захвачен.
    /// - What: для тестов, трогающих глобальный движок без harness.start
    ///   (напр. openLoginNoEngine): тот же лок, что у start/stop эпизодов.
    /// - Dependencies: `engineLock`.
    static func acquireEngineLock() async {
        await engineLock.acquire()
    }

    /// - Input: нет.
    /// - Output: нет — семафор отпущен (следующий эпизод разбудится).
    /// - What: парный к acquireEngineLock; освобождение — фоновой таской,
    ///   вызывающий поток не блокируется.
    /// - Dependencies: `engineLock`.
    static func releaseEngineLock() {
        Task { await engineLock.release() }
    }

    /// Стартует фейковый движок и возвращает его + прежние значения defaults.
    static func start(_ engine: FakeAPIServerEngine.Engine) async {
        await engineLock.acquire()
        UserDefaults.standard.set(engine.app.path, forKey: "engine.path")
        // Процессный `EngineStatusCenter`/`AntiBrowserTabManager` разделяются
        // параллельными suite'ами. Если центр уже `ready` (чужой движок),
        // `start(config:)` — no-op, и мосты остаются на ЧУЖОМ порту: тесты
        // уходили в реальный Chromium (2026-12-02). Останавливаем чужой
        // движок и поднимаем свой. `BrowserProcess.terminate()` не трогает
        // переиспользованный чужой процесс (process == nil), поэтому живой
        // Chromium пользователя не страдает.
        if EngineStatusCenter.shared.isReady {
            EngineStatusCenter.shared.stop()
        }
        EngineStatusCenter.shared.resetTabConfigurationForTesting()
        await EngineStatusCenter.shared.start(config: engine.config)
    }

    /// Полная зачистка: стоп движка, убийство слушателя порта, мосты,
    /// провайдеры, глобальный AppState, временные каталоги.
    static func stop(_ engine: FakeAPIServerEngine.Engine) {
        Task { await engineLock.release() }
        EngineStatusCenter.shared.stop()
        EngineStatusCenter.shared.resetTabConfigurationForTesting()
        BrowserProcess.terminateAnyRunningEngine(apiPort: engine.port)
        UserDefaults.standard.removeObject(forKey: "engine.path")
        UserDefaults.standard.removeObject(forKey: WebProviderStore.storageKey)
        __myCoderAppState = nil
        if ProcessInfo.processInfo.environment["KEEP_FAKE_SANDBOX"] == nil {
            try? FileManager.default.removeItem(at: engine.root)
        }
    }

    /// Изолированный AppState на тестовых defaults И изолированной БД.
    ///
    /// Общая `DatabaseManager.shared` (:memory: + файл) делилась между
    /// параллельными suite'ами: чужое состояние восстанавливало старый
    /// `selectedSession` и ломало `actions: select` (проверено 2026-12-02).
    static func makeAppState() -> AppState {
        AppState(
            defaults: UserDefaults(suiteName: "api-browser-\(UUID().uuidString)")!,
            databaseBridge: DatabaseBridge(db: .createInMemory())
        )
    }

    /// Вызывает `body`, синхронно установив глобальный `__myCoderAppState`
    /// НЕПОСРЕДСТВЕННО перед вызовом. Suites'ы одного процесса идут
    /// параллельно, и чужая suite может обнулить глобал между тестовыми
    /// вызовами (проверено: webLoginCheck-guards падали в чанковом прогоне).
    static func withAppState<T>(_ body: () async throws -> T) async rethrows -> T {
        __myCoderAppState = makeAppState()
        return try await body()
    }

    /// Симметрия для веток «app not ready»: глобал обнуляется синхронно
    /// непосредственно перед вызовом.
    static func withoutAppState<T>(_ body: () async throws -> T) async rethrows -> T {
        __myCoderAppState = nil
        return try await body()
    }

    /// Сеет конфиги провайдеров в общее хранилище (handlers читают standard).
    static func seedProviders(_ configs: [WebProviderConfig]) {
        WebProviderStore.save(configs)
    }

    /// Чистит standard-defaults после сидов: store персистит на диск, и
    /// параллельные suite'ы чанка (AppState() со standard-доменом) видят
    /// чужие "web:p1" в providerOptions (проверено 2026-11-19).
    static func clearProviders() {
        WebProviderStore.save([])
        UserDefaults.standard.removeObject(forKey: WebProviderStore.storageKey)
    }

    /// Разбирает JSON-ответ handler'а. Хендлеры возвращают полный HTTP-ответ
    /// («HTTP/1.1 200 OK\\r\\n...\\r\\n\\r\\n{json}») — тело идёт после
    /// двойного перевода строки.
    static func json(_ response: String) -> [String: Any] {
        let raw = response
        let body: String
        if let range = raw.range(of: "\r\n\r\n") {
            body = String(raw[range.upperBound...])
        } else {
            body = raw
        }
        return (try? JSONSerialization.jsonObject(
            with: Data(body.utf8)) as? [String: Any]) ?? [:]
    }
}
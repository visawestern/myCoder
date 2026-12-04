import Foundation
import Darwin
import Testing
@testable import myCoder

/// Покрытие `BrowserProcess` реальными процессами: фейковый движок
/// (shell + python REST-сервер), запуск и готовность, lock-файл, профиль,
/// watchdog-перезапуски (мёртвый процесс и три молчащие пробы), мягкое
/// завершение и зачистка чужого движка по порту.
///
/// Входы: временный каталог профиля, свободный порт 127.0.0.1, скрипты
/// движка с разным поведением (сервер / мгновенный выход / молчание / счётчик).
/// Выходы: проверенные состояния процесса, файлы профиля и типизированные
/// ошибки. Зависимости: только Foundation, Darwin и python3.
@MainActor
@Suite("BrowserProcess — запуск, watchdog и завершение", .serialized, .enabled(if: ManualTestGate.isEnabled))
struct BrowserProcessRuntimeTests {

    // MARK: - окружение

    struct Sandbox {
        let root: URL
        let engine: AntiBrowserEngineInfo
        let profile: URL
        let port: Int
        let counter: URL
    }

    let serverSource = """
    import sys, time
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass
        def do_GET(self):
            body = b"ok"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    PORT = int(sys.argv[1])
    DEADLINE = time.time() + 15
    # Порт может быть на секунду занят чужом процессом (эфемерный диапазон
    # общий для всех suites): ждём, как это делает настоящий движок, вместо
    # того чтобы умирать с «Address already in use».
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

    enum RuntimeTestError: Error { case noPort }

    /// Ждёт выход процесса на уровне ОС. `Process.waitUntilExit()` на
    /// главном акторе требует прокачки run loop и под нагрузкой полного
    /// прогона может не разблокироваться никогда (проверено 2026-11-16).
    func waitForExitSync(_ process: Process, attempts: Int = 60) {
        let pid = process.processIdentifier
        for _ in 0..<attempts where kill(pid, 0) == 0 {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Свободный порт: биндим сокет на 0, забираем номер и закрываем.
    func freePort() throws -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import socket
        def candidate():
            s = socket.socket()
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
            s.close()
            return port
        def truly_free(port):
            # Эфемерный диапазон общий со всеми suites: порт, свободный по
            # первому бинду, мог быть уже занят чужим сервером. Только
            # успешный ПОВТОРНЫЙ бинд доказывает, что порт свободен.
            t = socket.socket()
            try:
                t.bind(("127.0.0.1", port))
                t.close()
                return True
            except OSError:
                return False
        found = None
        for _ in range(20):
            port = candidate()
            if truly_free(port):
                found = port
                break
        if found is None:
            raise SystemExit(1)
        print(found)
        """]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        waitForExitSync(process)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        guard let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 0 else {
            throw RuntimeTestError.noPort
        }
        return port
    }

    /// Создаёт песочницу с серверным скриптом и движком-заглушкой.
    func makeSandbox() throws -> Sandbox {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-bp-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: root,
                                                withIntermediateDirectories: true)
        let server = root.appendingPathComponent("server.py")
        try serverSource.write(to: server, atomically: true, encoding: .utf8)
        let counter = root.appendingPathComponent("runs.txt")
        let port = try freePort()
        let engineDir = root.appendingPathComponent("Chromium.app/Contents/MacOS",
                                                    isDirectory: true)
        try FileManager.default.createDirectory(at: engineDir,
                                                withIntermediateDirectories: true)
        let binary = engineDir.appendingPathComponent("Chromium")
        // Заглушка: мгновенный выход (тест перезапишет её перед запуском).
        try "#!/bin/sh\nexit 1\n"
            .write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let info = AntiBrowserEngineInfo(
            appURL: root.appendingPathComponent("Chromium.app"),
            binaryURL: binary,
            version: "test")
        let profile = root.appendingPathComponent("profile", isDirectory: true)
        return Sandbox(root: root, engine: info, profile: profile,
                       port: port, counter: counter)
    }

    /// Пишет скрипт движка и гарантирует shebang и execute-bit.
    /// `Data.write(to:atomically:)` пересоздаёт файл (rename) и может потерять
    /// права, поэтому chmod всегда устанавливается после записи; текст без
    /// shebang OS попытается запустить как бинарник («Exec format error»).
    func writeEngineScript(_ script: String, to sandbox: Sandbox) throws {
        let url = sandbox.engine.binaryURL
        let shebang = script.hasPrefix("#!/bin/sh") ? "" : "#!/bin/sh\n"
        try (shebang + script).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func serverCommand(port: Int, root: URL) -> String {
        "exec /usr/bin/python3 \"\(root.appendingPathComponent("server.py").path)\" \(port)"
    }

    /// Скрипт: первый запуск — `first`, остальные — `later`.
    func counterScript(_ sandbox: Sandbox,
                               first: String,
                               later: String) -> String {
        """
        #!/bin/sh
        echo "counter: start pid=$$ N=$(cat "\(sandbox.counter.path)" 2>/dev/null || echo '<none>')" >&2
        COUNTER="\(sandbox.counter.path)"
        N=$(cat "$COUNTER" 2>/dev/null || echo 0)
        N=$((N+1))
        echo "$N" > "$COUNTER"
        echo "counter: incremented to N=$N pid=$$" >&2
        if [ "$N" -lt 2 ]; then
          \(first)
        fi
        \(later)
        """
    }

    func makeProcess(_ sandbox: Sandbox, timeout: TimeInterval = 10)
        -> BrowserProcess {
        BrowserProcess(config: BrowserProcess.Config(
            profileDir: sandbox.profile,
            apiPort: sandbox.port,
            engine: sandbox.engine))
    }

    func cleanup(_ sandbox: Sandbox, _ process: BrowserProcess?) {
        process?.terminate()
        try? FileManager.default.removeItem(at: sandbox.root)
    }

    func probe(port: Int) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/version") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.3
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    /// Ждёт, пока URL ответит 200 (для «чужого» сервера).
    func waitForServer(port: Int, attempts: Int = 100) async -> Bool {
        for _ in 0..<attempts {
            if await probe(port: port) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    func startForeignServer(port: Int, root: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [root.appendingPathComponent("server.py").path,
                             "\(port)"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        return process
    }

    // MARK: - конфигурация

    @Test("Config: apiBase, launchArguments и профиль по умолчанию")
    func configuration() {
        let engine = AntiBrowserEngineInfo(
            appURL: URL(fileURLWithPath: "/tmp/A.app"),
            binaryURL: URL(fileURLWithPath: "/tmp/A.app/Chromium"),
            version: "1")
        let custom = BrowserProcess.Config(profileDir: URL(fileURLWithPath: "/tmp/p"),
                                           apiPort: 1234, engine: engine)
        #expect(custom.apiBase == "http://127.0.0.1:1234")
        #expect(custom.launchArguments == ["--user-data-dir=/tmp/p"])

        let standard = BrowserProcess.Config(engine: engine)
        #expect(standard.apiPort == 5390)
        #expect(standard.apiBase == "http://127.0.0.1:5390")
        #expect(!standard.profileDir.path.isEmpty)
        #expect(standard.launchArguments.count == 1)
    }

    @Test("BrowserProcessError: все описания непустые")
    func errorDescriptions() {
        #expect(BrowserProcessError.portOccupied(port: 1).localizedDescription.contains("1"))
        #expect(BrowserProcessError.timeout(seconds: 2).localizedDescription.contains("2"))
        #expect(!BrowserProcessError.exitedEarly.localizedDescription.isEmpty)
    }

    // MARK: - базовые состояния

    @Test("isRunning/isReachable: без процесса и без сервера")
    func idleState() async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox, nil) }
        let process = makeProcess(sandbox)
        #expect(!process.isRunning)
        let reachable = await process.isReachable(timeout: 0.2)
        #expect(!reachable)
    }

    @Test("ensureRunning: отсутствующий бинарник → EngineLocatorError")
    func missingBinary() async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox, nil) }
        let missing = AntiBrowserEngineInfo(
            appURL: sandbox.engine.appURL,
            binaryURL: sandbox.root.appendingPathComponent("nope"),
            version: "test")
        let process = BrowserProcess(config: BrowserProcess.Config(
            profileDir: sandbox.profile, apiPort: sandbox.port, engine: missing))
        do {
            try await process.ensureRunning(timeout: 1)
            Issue.record("ожидалась ошибка отсутствия движка")
        } catch {
            if case EngineLocatorError.notFound = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    @Test("ensureRunning: чужой сервер на порту → portOccupied")
    func foreignServerOnPort() async throws {
        let sandbox = try makeSandbox()
        let foreign = try startForeignServer(port: sandbox.port, root: sandbox.root)
        defer {
            foreign.terminate()
            waitForExitSync(foreign)
            cleanup(sandbox, nil)
        }
        let ready = await waitForServer(port: sandbox.port)
        #expect(ready)

        let process = makeProcess(sandbox)
        do {
            try await process.ensureRunning(timeout: 1)
            Issue.record("ожидалась ошибка занятого порта")
        } catch {
            if case BrowserProcessError.portOccupied(let port) = error {
                #expect(port == sandbox.port)
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    @Test("ensureRunning: чужой сервер + наш lock-файл → считаем своим")
    func ownedLockFile() async throws {
        let sandbox = try makeSandbox()
        let foreign = try startForeignServer(port: sandbox.port, root: sandbox.root)
        defer {
            foreign.terminate()
            waitForExitSync(foreign)
            cleanup(sandbox, nil)
        }
        let ready = await waitForServer(port: sandbox.port)
        #expect(ready)

        try FileManager.default.createDirectory(at: sandbox.profile,
                                                withIntermediateDirectories: true)
        let lock = sandbox.profile.appendingPathComponent("mycoder.lock")
        try "\(getpid())\n".write(to: lock, atomically: true, encoding: .utf8)

        let process = makeProcess(sandbox)
        try await process.ensureRunning(timeout: 1)
        // Процесс не запускали — он чужой, но помечен как «наш» через lock-файл.
        #expect(!process.isRunning)
    }

    @Test("ensureRunning: lock-файл с мёртвым PID → portOccupied")
    func deadLockFile() async throws {
        let sandbox = try makeSandbox()
        let foreign = try startForeignServer(port: sandbox.port, root: sandbox.root)
        defer {
            foreign.terminate()
            waitForExitSync(foreign)
            cleanup(sandbox, nil)
        }
        let ready = await waitForServer(port: sandbox.port)
        #expect(ready)

        try FileManager.default.createDirectory(at: sandbox.profile,
                                                withIntermediateDirectories: true)
        let lock = sandbox.profile.appendingPathComponent("mycoder.lock")
        try "999999\n".write(to: lock, atomically: true, encoding: .utf8)

        let process = makeProcess(sandbox)
        do {
            try await process.ensureRunning(timeout: 1)
            Issue.record("ожидалась ошибка занятого порта")
        } catch {
            if case BrowserProcessError.portOccupied = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    // MARK: - запуск и завершение
}

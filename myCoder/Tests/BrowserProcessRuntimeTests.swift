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
@Suite("BrowserProcess — запуск, watchdog и завершение", .serialized)
struct BrowserProcessRuntimeTests {

    // MARK: - окружение

    private struct Sandbox {
        let root: URL
        let engine: AntiBrowserEngineInfo
        let profile: URL
        let port: Int
        let counter: URL
    }

    private let serverSource = """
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

    private enum RuntimeTestError: Error { case noPort }

    /// Ждёт выход процесса на уровне ОС. `Process.waitUntilExit()` на
    /// главном акторе требует прокачки run loop и под нагрузкой полного
    /// прогона может не разблокироваться никогда (проверено 2026-11-16).
    private func waitForExitSync(_ process: Process, attempts: Int = 60) {
        let pid = process.processIdentifier
        for _ in 0..<attempts where kill(pid, 0) == 0 {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Свободный порт: биндим сокет на 0, забираем номер и закрываем.
    private func freePort() throws -> Int {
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
    private func makeSandbox() throws -> Sandbox {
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
    private func writeEngineScript(_ script: String, to sandbox: Sandbox) throws {
        let url = sandbox.engine.binaryURL
        let shebang = script.hasPrefix("#!/bin/sh") ? "" : "#!/bin/sh\n"
        try (shebang + script).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func serverCommand(port: Int, root: URL) -> String {
        "exec /usr/bin/python3 \"\(root.appendingPathComponent("server.py").path)\" \(port)"
    }

    /// Скрипт: первый запуск — `first`, остальные — `later`.
    private func counterScript(_ sandbox: Sandbox,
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

    private func makeProcess(_ sandbox: Sandbox, timeout: TimeInterval = 10)
        -> BrowserProcess {
        BrowserProcess(config: BrowserProcess.Config(
            profileDir: sandbox.profile,
            apiPort: sandbox.port,
            engine: sandbox.engine))
    }

    private func cleanup(_ sandbox: Sandbox, _ process: BrowserProcess?) {
        process?.terminate()
        try? FileManager.default.removeItem(at: sandbox.root)
    }

    private func probe(port: Int) async -> Bool {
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
    private func waitForServer(port: Int, attempts: Int = 100) async -> Bool {
        for _ in 0..<attempts {
            if await probe(port: port) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    private func startForeignServer(port: Int, root: URL) throws -> Process {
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

    @Test("ensureRunning: профиль, lock-файл и terminate")
    func launchAndTerminate() async throws {
        let sandbox = try makeSandbox()
        try writeEngineScript(serverCommand(port: sandbox.port,
                                           root: sandbox.root),
                              to: sandbox)

        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }
        // При полном прогоне (тысячи параллельных тестов) подъём python-сервера
        // может занимать заметно дольше, чем в одиночном прогоне.
        try await process.ensureRunning(timeout: 45)

        #expect(process.isRunning)
        let lock = sandbox.profile.appendingPathComponent("mycoder.lock")
        #expect(FileManager.default.fileExists(atPath: lock.path))
        #expect(FileManager.default.fileExists(
            atPath: sandbox.profile.appendingPathComponent("Local State").path))
        #expect(FileManager.default.fileExists(
            atPath: sandbox.profile.appendingPathComponent("Default/Preferences").path))
        #expect(FileManager.default.fileExists(
            atPath: sandbox.profile.appendingPathComponent("antibrowser-engine.log").path))

        // PID запоминаем до terminate(): после него `self.process = nil`, и
        // `processIdentifier` вернул бы -1 (kill(-1, 0) традиционно успешен).
        let pid = process.processIdentifier
        process.terminate()
        // OS-уровень: `isRunning` зависит от доставки уведомления Foundation.
        #expect(kill(pid, 0) != 0)
        #expect(!FileManager.default.fileExists(atPath: lock.path))
    }

    @Test("ensureRunning: повторный вызов при живом процессе — ранний возврат")
    func relaunchWhileRunning() async throws {
        let sandbox = try makeSandbox()
        try writeEngineScript(serverCommand(port: sandbox.port,
                                           root: sandbox.root),
                              to: sandbox)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }

        // Первый запуск — настоящий python-сервер: под полным прогоном (тысячи
        // параллельных тестов) его подъятие занимает заметно дольше 10с
        // (проверено: timeout(seconds: 10.0) в полном прогоне 2026-11-16).
        try await process.ensureRunning(timeout: 45)
        #expect(process.isRunning)
        // Второй вызов: API отвечает, процесс жив → isOwnedProcessAlive() == true.
        try await process.ensureRunning(timeout: 1)
        #expect(process.isRunning)
    }

    @Test("ensureRunning: лог-каталог вместо файла → stdout/stderr в nullDevice")
    func launchWithUnwritableLog() async throws {
        let sandbox = try makeSandbox()
        // Мешаем созданию лога: по пути должен оказаться каталог, а не файл —
        // `FileHandle(forWritingTo:)` бросает, `openEngineLog()` возвращает nil,
        // процесс пишет stdout/stderr в `FileHandle.nullDevice`.
        let logPath = sandbox.profile.appendingPathComponent("antibrowser-engine.log")
        try FileManager.default.createDirectory(at: logPath,
                                                withIntermediateDirectories: true)

        try writeEngineScript(serverCommand(port: sandbox.port,
                                           root: sandbox.root),
                              to: sandbox)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }
        try await process.ensureRunning(timeout: 45)
        #expect(process.isRunning)
    }

    @Test("waitUntilReady: процесс жив, но API молчит → timeout")
    func waitTimeout() async throws {
        let sandbox = try makeSandbox()
        try writeEngineScript("exec /bin/sleep 30\n", to: sandbox)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }

        do {
            try await process.ensureRunning(timeout: 0.3)
            Issue.record("ожидался таймаут готовности")
        } catch {
            if case BrowserProcessError.timeout(let seconds) = error {
                #expect(seconds == 0.3)
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(process.isRunning)
    }

    @Test("waitUntilReady: процесс завершился сразу → exitedEarly")
    func exitedEarly() async throws {
        let sandbox = try makeSandbox()
        try writeEngineScript("exit 1\n", to: sandbox)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }

        do {
            try await process.ensureRunning(timeout: 5)
            Issue.record("ожидалась ошибка раннего выхода")
        } catch {
            if case BrowserProcessError.exitedEarly = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    @Test("terminate без процесса — тихий no-op")
    func terminateWithoutProcess() throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox, nil) }
        let process = makeProcess(sandbox)
        process.terminate()
        #expect(!process.isRunning)
    }

    // MARK: - watchdog

    @Test("watchdog: без процесса и при живом API — ранние возвраты")
    func watchdogNoop() async throws {
        let sandbox = try makeSandbox()
        let idle = makeProcess(sandbox)
        try await idle.watchdogRestartIfNeeded()
        #expect(!idle.isRunning)

        try writeEngineScript(serverCommand(port: sandbox.port,
                                           root: sandbox.root),
                              to: sandbox)
        let live = makeProcess(sandbox)
        defer { cleanup(sandbox, live) }
        try await live.ensureRunning(timeout: 10)
        try await live.watchdogRestartIfNeeded()
        #expect(live.isRunning)
    }

    @Test("watchdog: мёртвый процесс → перезапуск вторым запуском")
    func watchdogRestartsDeadProcess() async throws {
        let sandbox = try makeSandbox()
        let script = counterScript(sandbox,
                                   first: "exit 1",
                                   later: serverCommand(port: sandbox.port,
                                                       root: sandbox.root))
        try writeEngineScript(script, to: sandbox)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }

        do {
            try await process.ensureRunning(timeout: 5)
            Issue.record("первый запуск должен был упасть")
        } catch {
            // ожидаемо: первый запуск завершается сразу
        }
        try await process.watchdogRestartIfNeeded()
        #expect(process.isRunning)
        let runs = try String(contentsOf: sandbox.counter, encoding: .utf8)
        #expect(runs.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
    }

    @Test("watchdog: три молчащие пробы → перезапуск вторым запуском")
    func watchdogSilentProbes() async throws {
        let sandbox = try makeSandbox()
        // «Живой, но молчащий» процесс должен пережить 3 пробы + 2с паузу
        // + перезапуск. Под нагрузкой полного прогона 30с истекало раньше
        // (тест занимал ~34с) → sleep умирал сам → .exitedEarly вместо
        // ожидаемого рестарта. Аналогичный фикс уже в removeOnlyCompletedTasks.
        let script = counterScript(sandbox,
                                   first: "exec /bin/sleep 120",
                                   later: serverCommand(port: sandbox.port,
                                                       root: sandbox.root))
        try writeEngineScript(script, to: sandbox)
        // Seed счётчика самим тестом: гонка shell-записи между запусками
        // делала тест недетерминированным (первый процесс мог не успеть
        // записать файл до SIGTERM от watchdog).
        try "0".write(to: sandbox.counter, atomically: true, encoding: .utf8)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }

        // Первый запуск остаётся живым, но не отвечает: получаем timeout.
        do {
            try await process.ensureRunning(timeout: 0.3)
        } catch {
            // ожидаемо
        }
        #expect(process.isRunning)

        try await process.watchdogRestartIfNeeded()
        try await process.watchdogRestartIfNeeded()
        #expect(process.isRunning) // порог ещё не достигнут
        try await process.watchdogRestartIfNeeded()
        #expect(process.isRunning)
        let runs = try String(contentsOf: sandbox.counter, encoding: .utf8)
        #expect(runs.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
    }

    @Test("watchdog: API ожило после неудачных проб → сброс счётчика")
    func watchdogRecoversAfterFailures() async throws {
        let sandbox = try makeSandbox()
        let marker = sandbox.root.appendingPathComponent("ready")
        let serverScript = """
        import sys, os, time
        from http.server import BaseHTTPRequestHandler, HTTPServer

        MARKER = sys.argv[2]

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass
            def do_GET(self):
                if os.path.exists(MARKER):
                    code, body = 200, b"ok"
                else:
                    code, body = 503, b"not ready"
                self.send_response(code)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        PORT = int(sys.argv[1])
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
        let scriptPath = sandbox.root.appendingPathComponent("delayed_server.py")
        try serverScript.write(to: scriptPath, atomically: true, encoding: .utf8)
        try writeEngineScript("""
        exec /usr/bin/python3 "\(scriptPath.path)" \(sandbox.port) "\(marker.path)"
        """, to: sandbox)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }

        // Сервер отвечает 503: ensureRunning даёт таймаут, процесс жив.
        do {
            try await process.ensureRunning(timeout: 0.3)
        } catch {
            // ожидаемо
        }
        #expect(process.isRunning)

        // Две неудачные пробы: счётчик = 2.
        try await process.watchdogRestartIfNeeded()
        try await process.watchdogRestartIfNeeded()

        // «Оживляем» API: создаём маркер — теперь сервер отвечает 200.
        try Data().write(to: marker)
        let ready = await waitForServer(port: sandbox.port)
        #expect(ready)

        // Третья проба видит живой API при ненулевом счётчике:
        // ветка «API снова отвечает после N неудачных проб» + сброс.
        try await process.watchdogRestartIfNeeded()
        #expect(process.isRunning)
    }

    @Test("terminate: процесс игнорирует SIGTERM → kill после deadline")
    func terminateForceKill() async throws {
        let sandbox = try makeSandbox()
        let pidFile = sandbox.root.appendingPathComponent("engine.pid")
        // Python игнорирует SIGINT/SIGTERM/SIGHUP/SIGQUIT и держит процесс
        // живым — мягкое завершение не сработает, останется kill.
        // PID пишется SAMIM Python ПОСЛЕ установки SIG_IGN: пока файл не
        // появился, процесс ещё не готов игнорировать сигналы. Shell-вая
        // запись `echo $$` создавала файл раньше, и terminate() успевал
        // завершить процесс мягко (0.2с вместо ожидаемых >=4.5с).
        let ignore = """
        import sys, signal, time, os
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        signal.signal(signal.SIGHUP, signal.SIG_IGN)
        signal.signal(signal.SIGQUIT, signal.SIG_IGN)
        with open(r"\(pidFile.path)", "w") as f:
            f.write(str(os.getpid()))
        print("ignorer: up pid=%d" % os.getpid(), file=sys.stderr, flush=True)
        while True:
            time.sleep(1)
        """
        let scriptPath = sandbox.root.appendingPathComponent("ignorer.py")
        try ignore.write(to: scriptPath, atomically: true, encoding: .utf8)
        try writeEngineScript("""
        exec /usr/bin/python3 "\(scriptPath.path)"
        """, to: sandbox)
        let process = makeProcess(sandbox)
        defer { cleanup(sandbox, process) }

        do {
            try await process.ensureRunning(timeout: 0.3)
        } catch {
            // ожидаемо: запустился, но молчит
        }
        #expect(process.isRunning)

        // PID, записанный самим движком. Под нагрузкой полного прогона
        // shell-скрипт не успевает записать файл за 0.3s — ждём появления
        // ограниченным числом попыток (не бесконечный gate).
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidFile.path) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let pidText = try String(contentsOf: pidFile, encoding: .utf8)
        let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        #expect(pid > 0)

        let start = Date()
        process.terminate()
        #expect(Date().timeIntervalSince(start) >= 4.5)
        // Процесс должен исчезнуть из системы (kill(pid, 0) != 0) —
        // проверяем на уровне ОС, не полагаясь на прокачку NSTask.
        var gone = false
        for _ in 0..<20 {
            if kill(pid, 0) != 0 { gone = true; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(gone)
    }

    // MARK: - зачистка чужого движка

    @Test("terminateAnyRunningEngine: нет сервера — быстрый возврат")
    func terminateAnyEngineWithoutServer() async throws {
        let port = try freePort()
        BrowserProcess.terminateAnyRunningEngine(apiPort: port)
    }

    @Test("terminateAnyRunningEngine: живой сервер получает SIGTERM")
    func terminateAnyEngineKillsServer() async throws {
        let sandbox = try makeSandbox()
        let foreign = try startForeignServer(port: sandbox.port, root: sandbox.root)
        defer {
            if foreign.isRunning {
                foreign.terminate()
                waitForExitSync(foreign)
            }
            cleanup(sandbox, nil)
        }
        let ready = await waitForServer(port: sandbox.port)
        #expect(ready)

        BrowserProcess.terminateAnyRunningEngine(apiPort: sandbox.port)
        waitForExitSync(foreign)
        // Проверяем на уровне ОС: `isRunning` зависит от доставки
        // уведомления Foundation и без прокачки run loop может не обновиться.
        #expect(kill(foreign.processIdentifier, 0) != 0)
    }
}

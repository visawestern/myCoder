import Foundation
import Darwin
import Testing
@testable import myCoder

extension BrowserProcessRuntimeTests {
    @Test("ensureRunning: профиль, lock-файл и terminate")
    func launchAndTerminate() async throws {
        let sandbox = try makeSandbox()
        let server = serverCommand(port: sandbox.port, root: sandbox.root)
        try writeEngineScript("""
        echo sk-fake-output-marker-0123456789
        echo nvapi-fake-error-marker-0123456789 >&2
        \(server)
        """, to: sandbox)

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
        let logURL = sandbox.profile.appendingPathComponent("antibrowser-engine.log")
        let log = try String(contentsOf: logURL, encoding: .utf8)
        #expect(log.contains("launch pid="))
        #expect(!log.contains("fake-output-marker"))
        #expect(!log.contains("fake-error-marker"))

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

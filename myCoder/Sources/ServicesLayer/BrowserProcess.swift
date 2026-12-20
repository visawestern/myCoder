import Foundation
import Synchronization
import Darwin

import MyCoderCore
import MyCoderStorage
/// Процесс-менеджер браузера AntiBrowser: запуск, ожидание готовности,
/// watchdog-перезапуск и завершение. Один процесс на всё приложение.
@MainActor
package final class BrowserProcess {

    package struct Config {
        package static let defaultProfileDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MyCoder/AntiBrowserProfile")

        package var profileDir: URL = defaultProfileDir
        package var apiPort: Int = 5390
        package var engine: AntiBrowserEngineInfo
        /// Безоконный режим движка (owner directive 2026-12-03): рабочие
        /// сессии `browser_fetch` идут headless, а окно поднимается только по
        /// явному «Войти» — иначе логин негде вводить.
        package var headless: Bool = false

        package init(profileDir: URL = defaultProfileDir, apiPort: Int = 5390, engine: AntiBrowserEngineInfo, headless: Bool = false) {
            self.profileDir = profileDir
            self.apiPort = apiPort
            self.engine = engine
            self.headless = headless
        }

        package var apiBase: String { "http://127.0.0.1:\(apiPort)" }

        /// Постоянный профиль всегда; `--headless=new` — только для рабочих
        /// сессий. Профиль общий, поэтому вход и cookies сохраняются в любом
        /// режиме.
        package var launchArguments: [String] {
            var args = ["--user-data-dir=\(profileDir.path)"]
            if headless { args.append(BrowserLaunchModeLogic.headlessFlag) }
            return args
        }
    }

    private(set) var config: Config
    /// PID запущенного движка или -1. Нужен, чтобы завершение можно было
    /// проверять на уровне ОС (`kill(pid, 0)`), не полагаясь на доставку
    /// уведомлений `Process` через run loop (они могут не прийти под
    /// нагрузкой — тогда метод завершения завис бы навсегда).
    package var processIdentifier: pid_t { process?.processIdentifier ?? -1 }
    private var process: Process?
    /// Путь lock-файла «наш/чужой» процесса: вычисляется от профиля, чтобы
    /// владение портом проверялось даже до первого запуска (когда лог ещё
    /// не писался). Раньше хранился nil до `launchSilently()`.
    private var lockFileURL: URL {
        config.profileDir.appendingPathComponent("mycoder.lock")
    }
    private var engineLogHandle: FileHandle?
    /// Движок подключён по API к уже живому процессу (не наш Process):
    /// terminate/stop его НЕ закрывают (owner 2026-12-15).
    private var isExternalEngine = false
    /// Проба живости не должна убивать браузер на одиночном таймауте:
    /// под нагрузкой (несколько тяжёлых сайтов) UI-поток отвечает медленнее
    /// 2 с, и раньше watchdog принимал это за смерть процесса. Теперь нужен
    /// ряд подряд идущих неудачных проб.
    private var consecutiveProbeFailures = 0
    private static let probeTimeout: TimeInterval = 5
    private static let probeFailureThreshold = 3

    /// Лог движка рядом с профилем: раньше stderr уходил в /dev/null, и
    /// причина завершения браузера была невидима.
    private var engineLogURL: URL {
        config.profileDir.appendingPathComponent("antibrowser-engine.log")
    }

    // MARK: - Состояние

    package var isRunning: Bool {
        guard let process, process.isRunning else { return false }
        return true
    }

    /// Живой ли процесс браузера сейчас отвечает на локальный REST API.
    /// - Input: `timeout` — TimeInterval
    /// - Output: Bool
    /// - What: Живой ли процесс браузера сейчас отвечает на локальный REST API.
    /// - Dependencies: `TimeInterval`, `URLRequest`, `URLSession.shared`, `HTTPURLResponse`
    package func isReachable(timeout: TimeInterval = 2) async -> Bool {
        guard let url = URL(string: "\(config.apiBase)/version") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return false
        }
        return true
    }

    // MARK: - Запуск

    /// Запускает (или переиспользует) браузер и ждёт готовности REST API.
    ///
    /// - Input: `timeout` — сколько ждать готовности после запуска.
    /// - Output: none; бросает при отказе запуска.
    /// - What: порт занят живым AntiBrowser → подключаемся к нему по API
    ///   и НИКОГДА не закрываем чужой процесс (owner 2026-12-15); порт занят
    ///   чужой программой → прежний отказ; порт свободен → свой запуск.
    /// - Dependencies: `BrowserProcessAdoptLogic`, `isReachable`.
    package func ensureRunning(timeout: TimeInterval = 60) async throws {
        if await isReachable() {
            switch await BrowserProcessAdoptLogic.decide(
                port: config.apiPort,
                lockPID: lockPID(),
                ownedAlive: isOwnedProcessAlive(),
                versionBody: await fetchVersionBody()
            ) {
            case .adopt:
                adoptLiveEngine()
                return
            case .refusePortOccupied:
                throw BrowserProcessError.portOccupied(port: config.apiPort)
            case .launch:
                break
            }
        }
        try launchSilently()
        try await waitUntilReady(timeout: timeout)
    }

    /// Тема Adopt/foreign решения — см. `BrowserProcessAdoptLogic`.
    /// - Input: нет
    /// - Output: String?
    /// - What: Тема Adopt/foreign решения — см. `BrowserProcessAdoptLogic`.
    /// - Dependencies: `URLRequest`, `URLSession.shared`, `HTTPURLResponse`
    private func fetchVersionBody() async -> String? {
        guard let url = URL(string: "\(config.apiBase)/version") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// - Input: нет входов.
    /// - Output: PID из lock-файла профиля или nil.
    /// - What: чтение нашего маркера владения живым движком.
    /// - Dependencies: lock-файл профиля.
    private func lockPID() -> Int32? {
        guard let text = try? String(contentsOf: lockFileURL, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return nil }
        return pid
    }

    /// Забрать живой движок с занятого порта под своё управление по API.
    ///
    /// - Input: нет входов.
    /// - Output: none.
    /// - What: пишет PID слушателя в lock-файл и помечает процесс внешним:
    ///   `terminate()` такой движок НЕ трогает (owner 2026-12-15).
    /// - Dependencies: `listenerPID`, lock-файл профиля.
    private func adoptLiveEngine() {
        if let pid = Self.listenerPID(port: config.apiPort) {
            BrowserProcessAdoptLogic.writeLock(pid: pid, to: lockFileURL)
            log("adopt: подключились к живому AntiBrowser pid=\(pid) на порту \(config.apiPort) (не закрываем)")
        } else {
            log("adopt: подключились к живому AntiBrowser на порту \(config.apiPort), PID неизвестен")
        }
        isExternalEngine = true
        process = nil
    }

    /// PID процесса, слушающего TCP-порт (через lsof).
    ///
    /// - Input: `port` — TCP-порт.
    /// - Output: первый PID слушателя или nil.
    /// - What: `/usr/sbin/lsof -nP -iTCP:<port> -sTCP:LISTEN -t`.
    /// - Dependencies: lsof.
    package static func listenerPID(port: Int) -> Int32? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(2)
        while task.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if task.isRunning {
            task.terminate()
            return nil
        }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return out.split(separator: "\n").compactMap {
            Int32($0.trimmingCharacters(in: .whitespaces))
        }.first
    }

    /// - Input: нет (использует `config`).
    /// - Output: нет; бросает, если бинарь не найден или запуск не удался.
    /// - What: готовит профиль/lock-файл и запускает движок без окна.
    /// - Dependencies: `config`, `EngineLocatorError`, `FileManager`.
    private func launchSilently() throws {
        guard FileManager.default.fileExists(atPath: config.engine.binaryURL.path) else {
            throw EngineLocatorError.notFound
        }
        // Профиль и lock-файл.
        let fm = FileManager.default
        try fm.createDirectory(at: config.profileDir, withIntermediateDirectories: true)
        try? fm.removeItem(at: lockFileURL)

        let process = Process()
        process.executableURL = config.engine.binaryURL
        // Минимум следов в командной строке: профиль — единственный
        // обязательный аргумент. Геометрия окна задаётся кодом движка
        // (browser_window_state.cc: принудительно за экраном), первый запуск и
        // восстановление сессии — префсами профиля (prepareProfileForEngine).
        prepareProfileForEngine()
        process.arguments = config.launchArguments
        let handle = openEngineLog()
        process.standardOutput = handle ?? FileHandle.nullDevice
        process.standardError = handle ?? FileHandle.nullDevice
        try process.run()
        self.process = process
        writeLockFile(pid: process.processIdentifier)
        log("launch pid=\(process.processIdentifier) args=\(config.launchArguments.joined(separator: " "))")
    }

    /// Готовит профиль к запуску БЕЗ «светящихся» флагов командной строки:
    /// единый персистентный профиль, первый запуск уже пройден
    /// (first_run_completed), восстановление окон из сессии запрещено
    /// (session.restore_on_startup=4), флаг краша очищен (нет вопросика
    /// «Восстановить страницы?»), стартовое окно выключено, геометрия —
    /// за экраном. Правила живут в `EngineProfilePreparation` (чистые,
    /// покрыты тестами — пункт 5).
    /// - Input: нет
    /// - Output: нет
    /// - What: Готовит профиль к запуску БЕЗ «светящихся» флагов командной строки: единый персистентный профиль, первый запуск уже пройден (first_run_completed), восстановление окон из сессии запрещено (session.restore_on_startup=4), флаг краша очищен (нет вопросика «Восстановить страницы?»), стартовое окно выключено, геометрия — за экраном. Правила живут в `EngineProfilePreparation` (чистые, покрыты тестами — пункт 5).
    /// - Dependencies: `Local`, `State`, `Default`, `Preferences`, `EngineProfilePreparation.apply`
    private func prepareProfileForEngine() {
        // Local State: отметить первый запуск как пройденный; запретить
        // стартовое окно (движок запускается без окна, оно создаётся по
        // кнопке «Войти»).
        let localStatePath = config.profileDir.appendingPathComponent("Local State")
        // Default/Preferences: не восстанавливать окна; геометрия — за экраном.
        let prefsPath = config.profileDir
            .appendingPathComponent("Default", isDirectory: true)
            .appendingPathComponent("Preferences")

        let localState = readJSON(at: localStatePath)
        let prefs = readJSON(at: prefsPath)
        let prepared = EngineProfilePreparation.apply(localState: localState, preferences: prefs)
        writeJSON(prepared.localState, to: localStatePath)
        writeJSON(prepared.preferences, to: prefsPath)
        log("профиль подготовлен: единый профиль, восстановление выключено, окно за экраном")
    }

    /// Читает JSON-файл профиля (или создаёт пустой словарь).
    /// - Input: `url` — URL
    /// - Output: [String: Any]
    /// - What: Читает JSON-файл профиля (или создаёт пустой словарь).
    /// - Dependencies: `JSONSerialization.jsonObject`
    private func readJSON(at url: URL) -> [String: Any] {
        if let data = try? Data(contentsOf: url),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return parsed
        }
        return [:]
    }

    /// Пишет JSON-словарь в файл профиля (создаёт каталоги при необходимости).
    /// - Input: `json` — [String: Any], `url` — URL
    /// - Output: нет
    /// - What: Пишет JSON-словарь в файл профиля (создаёт каталоги при необходимости).
    /// - Dependencies: `JSONSerialization.data`, `FileManager.default`
    private func writeJSON(_ json: [String: Any], to url: URL) {
        guard let out = try? JSONSerialization.data(withJSONObject: json,
                                                    options: [.sortedKeys]) else {
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? out.write(to: url, options: .atomic)
    }

    // MARK: - Готовность

    /// - Input: таймаут.
    /// - Output: нет; бросает по истечении или смерти процесса.
    /// - What: опрашивает `isReachable` до дедлайна.
    /// - Dependencies: `isReachable`, `process`.
    package func waitUntilReady(timeout: TimeInterval = 60) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await isReachable() {
                return
            }
            if let process, !process.isRunning {
                throw BrowserProcessError.exitedEarly
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw BrowserProcessError.timeout(seconds: timeout)
    }

    // MARK: - Watchdog

    /// Проверяет живость и перезапускает, если процесс умер или API молчит
    /// несколько проб подряд. Одиночный медленный ответ не считается смертью:
    /// под нагрузкой UI-поток браузера отвечает дольше короткого таймаута.
    /// - Input: нет
    /// - Output: нет
    /// - What: Проверяет живость и перезапускает, если процесс умер или API молчит несколько проб подряд. Одиночный медленный ответ не считается смертью: под нагрузкой UI-поток браузера отвечает дольше короткого таймаута.
    /// - Dependencies: `API`
    package func watchdogRestartIfNeeded() async throws {
        // Внешний движок (adopt): watchdog только наблюдает, рестарт чужого
        // процесса запрещён (owner 2026-12-15).
        if isExternalEngine { return }
        guard let process else { return }
        if await isReachable(timeout: Self.probeTimeout) {
            if consecutiveProbeFailures > 0 {
                log("watchdog: API снова отвечает после \(consecutiveProbeFailures) неудачных проб")
            }
            consecutiveProbeFailures = 0
            return
        }
        guard process.isRunning else {
            log("watchdog: процесс завершился (status=\(process.terminationStatus), reason=\(process.terminationReason.rawValue)) — перезапуск")
            consecutiveProbeFailures = 0
            terminate()
            try await ensureRunning()
            return
        }
        consecutiveProbeFailures += 1
        log("watchdog: API не отвечает \(consecutiveProbeFailures)/\(Self.probeFailureThreshold)")
        guard consecutiveProbeFailures >= Self.probeFailureThreshold else { return }
        consecutiveProbeFailures = 0
        log("watchdog: API молчит \(Self.probeFailureThreshold) проб подряд — перезапуск движка")
        terminate()
        try await Task.sleep(nanoseconds: 2_000_000_000)
        try await ensureRunning()
    }

    // MARK: - Завершение

    /// Зачищает любой процесс, слушающий порт движка (по умолчанию 5390).
    /// Страховка для выхода из приложения: даже если движок был поднят мимо
    /// EngineStatusCenter (например, вручную для отладки), myCoder не должен
    /// оставлять его жить в фоне (живой прогон 2026-11-04).
    /// - Input: `apiPort` — Int
    /// - Output: нет
    /// - What: Зачищает любой процесс, слушающий порт движка (по умолчанию 5390). Страховка для выхода из приложения: даже если движок был поднят мимо EngineStatusCenter (например, вручную для отладки), myCoder не должен оставлять его жить в фоне (живой прогон 2026-11-04).
    /// - Dependencies: `URLRequest`, `DispatchSemaphore`, `LockedFlag`, `URLSession.shared`, `HTTPURLResponse`, `Process`
    package static func terminateAnyRunningEngine(apiPort: Int = 5390) {
        let probe = "http://127.0.0.1:\(apiPort)/version"
        guard let url = URL(string: probe) else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 0.5
        let sem = DispatchSemaphore(value: 0)
        let probeResult = LockedFlag()
        URLSession.shared.dataTask(with: req) { _, response, _ in
            probeResult.set((response as? HTTPURLResponse)?.statusCode != nil)
            sem.signal()
        }.resume()
        guard sem.wait(timeout: .now() + 0.6) == .success, probeResult.value else { return }
        // Порт отвечает — ищем PID через lsof и шлём SIGTERM.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-iTCP:\(apiPort)", "-sTCP:LISTEN", "-t"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            // Ждём выхода на уровне ОС: `waitUntilExit()` на главном потоке
            // требует прокачки run loop и может не разблокироваться под
            // нагрузкой (lsof при этом уже записал вывод в pipe).
            let lsofDeadline = Date().addingTimeInterval(2)
            while task.isRunning && Date() < lsofDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            for line in out.split(separator: "\n") {
                // Порт может слушать чужая программа: убиваем только движок
                // с НАШИМ профилем (аудит 2026-12-11, F21).
                if let pid = Int(line.trimmingCharacters(in: .whitespaces)),
                   commandLineBelongsToOurEngine(commandLine(of: pid_t(pid)),
                                                 profileDir: Config.defaultProfileDir.path) {
                    posixKill(pid: pid_t(pid))
                }
            }
        } catch {
            // lsof недоступен — двигаемся дальше, EngineStatusCenter уже остановлен.
        }
    }

    /// - Input: командная строка процесса и путь профиля движка.
    /// - Output: true, если процесс запущен с `--user-data-dir=<профиль>`.
    /// - What: отличает наш движок от любой другой программы на том же порту.
    /// - Dependencies: нет (чистая функция).
    package static func commandLineBelongsToOurEngine(_ commandLine: String, profileDir: String) -> Bool {
        let flag = "--user-data-dir=\(profileDir)"
        guard let range = commandLine.range(of: flag) else { return false }
        // Сразу после пути — конец строки или пробел, а не продолжение имени
        // (`…/AntiBrowserProfile-other`).
        return range.upperBound == commandLine.endIndex
            || commandLine[range.upperBound] == " "
    }

    /// - Input: PID.
    /// - Output: командная строка процесса или пустая строка.
    /// - What: читает её через `/bin/ps -o command=`, ждёт не дольше 2 с.
    /// - Dependencies: `/bin/ps`.
    private static func commandLine(of pid: pid_t) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-o", "command=", "-p", String(pid)]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return "" }
        let deadline = Date().addingTimeInterval(2)
        while task.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if task.isRunning {
            task.terminate()
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// - Input: pid.
    /// - Output: нет.
    /// - What: SIGTERM, пауза 0.5 с, затем SIGKILL, если процесс жив.
    /// - Dependencies: `Darwin.kill`.
    private static func posixKill(pid: Int32) {
        if Darwin.kill(pid, SIGTERM) == 0 {
            Thread.sleep(forTimeInterval: 0.5)
            if Darwin.kill(pid, 0) == 0 { _ = Darwin.kill(pid, SIGKILL) }
        }
    }

    /// Завершает процесс движка: мягкий SIGTERM, затем SIGKILL на уровне ОС.
    /// Всё ожидание — через `kill(pid, 0)` + `Thread.sleep`, без опроса
    /// `Process.isRunning` и без чтения `terminationStatus`: под нагрузкой
    /// уведомления Foundation могут не быть доставлены (метод завис бы),
    /// а статус у живого процесса бросает NSException (проверено 2026-11-16).
    /// - Input: нет
    /// - Output: нет
    /// - What: Завершает процесс движка: мягкий SIGTERM, затем SIGKILL на уровне ОС. Всё ожидание — через `kill(pid, 0)` + `Thread.sleep`, без опроса `Process.isRunning` и без чтения `terminationStatus`: под нагрузкой уведомления Foundation могут не быть доставлены (метод завис бы), а статус у живого процесса бросает NSException (проверено 2026-11-16).
    /// - Dependencies: `SIGTERM`, `Darwin.kill`, `Thread.sleep`, `SIGKILL`, `FileManager.default`
    package func terminate() {
        if isExternalEngine {
            // Чужой живой Chromium не закрываем никогда (owner 2026-12-15):
            // stop() приложения лишь отсоединяется от него по API.
            log("terminate пропущен: движок внешний (adopt), процесс не трогаем")
            isExternalEngine = false
            return
        }
        guard let process else { return }
        let pid = process.processIdentifier
        if process.isRunning {
            log("terminate: отправляю SIGTERM pid=\(pid)")
            // SIGTERM: мягкое завершение. Раньше здесь был `interrupt()`,
            // то есть SIGINT (аудит 2026-12-11, F51).
            process.terminate()
        }
        // Даём шанс корректно закрыться. Опрос ТОЛЬКО на уровне ОС:
        // `Process.isRunning` требует прокачки run loop, а под нагрузкой
        // (полный прогон тысяч параллельных тестов) доставка уведомления
        // может не произойти — цикл завис бы навсегда.
        // Метод блокирует главный actor, поэтому ожидание короткое:
        // до 2 с на SIGTERM и до 1 с на SIGKILL (было 5 + 3, F51).
        var deadline = Date().addingTimeInterval(2)
        while Darwin.kill(pid, 0) == 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
        if Darwin.kill(pid, 0) == 0 {
            log("terminate: SIGTERM не сработал, kill pid=\(pid)")
            // Некоторые процессы игнорируют SIGTERM (напр. python с SIG_IGN):
            // добиваем SIGKILL напрямую на уровне ОС.
            _ = Darwin.kill(pid, SIGKILL)
            deadline = Date().addingTimeInterval(1)
            while Darwin.kill(pid, 0) == 0 && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        // Статус НЕ читаем: у ещё живого (или не переведённого) процесса
        // `terminationStatus` бросает NSException «task still running».
        let aliveAfterKill = Darwin.kill(pid, 0) == 0
        let suffix = aliveAfterKill ? " (не завершился после kill)" : ""
        log("terminate: выход pid=\(pid)\(suffix)")
        try? FileManager.default.removeItem(at: lockFileURL)
        engineLogHandle?.closeFile()
        engineLogHandle = nil
        self.process = nil
    }

    // MARK: - Лог движка

    /// Открывает лог движка на дозапись (переживает перезапуски — иначе
    /// следы предыдущего падения теряются) и возвращает handle для stdout/stderr.
    /// - Input: нет
    /// - Output: FileHandle?
    /// - What: Открывает лог движка на дозапись (переживает перезапуски — иначе следы предыдущего падения теряются) и возвращает handle для stdout/stderr.
    /// - Dependencies: `FileHandle`, `FileManager.default`
    private func openEngineLog() -> FileHandle? {
        let fm = FileManager.default
        let url = engineLogURL
        try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil) else {
                return nil
            }
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            return nil
        }
        _ = try? handle.seekToEnd()
        engineLogHandle?.closeFile()
        engineLogHandle = handle
        return handle
    }

    /// - Input: сообщение.
    /// - Output: нет.
    /// - What: пишет ISO-метку и текст в лог-хэндл движка.
    /// - Dependencies: `engineLogHandle`, `ISO8601DateFormatter`.
    private func log(_ message: String) {
        guard let handle = engineLogHandle else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[myCoder \(stamp)] \(message)\n"
        if let data = line.data(using: .utf8) {
            try? handle.write(contentsOf: data)
        }
    }

    // MARK: - Singleton

    /// - Input: нет.
    /// - Output: true, если процесс движка жив.
    /// - What: проверяет запущенный процесс или pid из lock-файла.
    /// - Dependencies: `process`, `lockFileURL`, `Darwin.kill`.
    private func isOwnedProcessAlive() -> Bool {
        if let process, process.isRunning {
            return true
        }
        guard let pidText = try? String(contentsOf: lockFileURL, encoding: .utf8),
              let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0,
              kill(pid, 0) == 0 else {
            return false
        }
        return true
    }

    /// - Input: pid.
    /// - Output: нет.
    /// - What: атомарно пишет pid в lock-файл.
    /// - Dependencies: `lockFileURL`.
    private func writeLockFile(pid: Int32) {
        let text = "\(pid)\n"
        _ = try? text.write(to: lockFileURL, atomically: true, encoding: .utf8)
    }
    package init(config: Config) {
        self.config = config
    }

}

/// Потокобезопасный флаг для ответа пробы порта: колбэк URLSession пишет
/// его на своём потоке, а читает вызывающий поток (F21). Значение под
/// `Mutex` (книга, п. 4.2).
private final class LockedFlag: Sendable {
    private let stored = Mutex(false)

    /// - Input: новое значение. - Output: none.
    /// - What: запись под замком. - Dependencies: `Mutex`.
    func set(_ newValue: Bool) {
        stored.withLock { $0 = newValue }
    }

    /// - Input: none. - Output: текущее значение.
    /// - What: чтение под замком. - Dependencies: `Mutex`.
    var value: Bool {
        stored.withLock { $0 }
    }
}

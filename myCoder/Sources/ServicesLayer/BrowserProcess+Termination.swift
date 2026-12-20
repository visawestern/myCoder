import Foundation
import Synchronization
import Darwin

import MyCoderCore
import MyCoderStorage

extension BrowserProcess {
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

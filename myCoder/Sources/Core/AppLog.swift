import Foundation

/// Единый файловый лог приложения (шов S3 плана модулизации):
/// раньше жил только в `MyCoderAPIServer.appendLog`, из-за чего
/// нижние слои (Core/Storage) не могли писать в лог, не тянув
/// весь API-сервер. Теперь реализация здесь, в Core;
/// `MyCoderAPIServer.appendLog` — тонкая обёртка для старых вызовов.
package enum AppLog {
    /// Общий предел: текущий файл и четыре архива, суммарно не более 50 МБ.
    package static let maxBytes: UInt64 = LogFile.maxBytes

    /// - Input: текст сообщения.
    /// - Output: нет (побочный эффект — запись в файл).
    /// - What: формирует строку `[HH:mm:ss.SSS] message` и дописывает её;
    ///   файл от `maxBytes` ротируется в `.1`, поэтому лог не растёт вечно.
    /// - Dependencies: `MyCoderPaths.logFile`, `LogFile`.
    package static func append(_ message: String) {
        let url = MyCoderPaths.logFile(
            name: "api-server.log",
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        append(message, to: url, maxBytes: maxBytes, now: Date())
    }

    /// Пишет шумную диагностическую строку только при уровне Debug.
    ///
    /// - Input: текст сообщения.
    /// - Output: нет.
    /// - What: по умолчанию (`Info`) запись пропускается; уровень берётся из
    ///   тех же сохранённых настроек, которые меняет экран General.
    /// - Dependencies: `AppSettings.load`, `append`.
    package static func debug(_ message: String) {
        let level = AppSettings.load().logLevel
        guard shouldLog(.debug, minimum: level) else { return }
        append(message)
    }

    /// Должна ли запись данного уровня попасть в лог.
    ///
    /// - Input: уровень записи и выбранный пользователем минимум.
    /// - Output: false только для Debug при минимуме Info.
    /// - What: чистая функция фильтра, покрыта без глобальных UserDefaults.
    /// - Dependencies: нет.
    package static func shouldLog(
        _ level: AppSettings.LogLevel,
        minimum: AppSettings.LogLevel
    ) -> Bool {
        level == .info || minimum == .debug
    }

    /// Тестируемый шов записи общего лога.
    ///
    /// - Input: сообщение, файл, порог ротации и время записи.
    /// - Output: нет (побочный эффект — запись в файл).
    /// - What: форматирует одну строку и передаёт её общему `LogFile`.
    /// - Dependencies: `LogFile.append`.
    package static func append(_ message: String, to url: URL, maxBytes: UInt64, now: Date) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: now))] \(message)\n"
        LogFile.append(line, to: url, maxBytes: maxBytes)
    }
}

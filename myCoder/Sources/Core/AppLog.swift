import Foundation

/// Единый файловый лог приложения (шов S3 плана модулизации):
/// раньше жил только в `MyCoderAPIServer.appendLog`, из-за чего
/// нижние слои (Core/Storage) не могли писать в лог, не тянув
/// весь API-сервер. Теперь реализация здесь, в Core;
/// `MyCoderAPIServer.appendLog` — тонкая обёртка для старых вызовов.
package enum AppLog {
    /// Порог ротации файла; сумма всех журналов ограничена общим `LogBudget`.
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

    /// Куда уходят строки об ошибках `attempt` вместо файла лога (книга, п. 5.1).
    /// Шов для тестов: значение привязано к задаче через `withValue`, поэтому
    /// параллельные тесты не видят строк друг друга, а прод (nil) пишет в файл.
    @TaskLocal package static var failureSink: (@Sendable (String) -> Void)? = nil

    /// Видимая замена молчаливому `try` с вопросом (книга улучшений, п. 5.1).
    ///
    /// - Input: `context` — что делали (попадёт в лог), `body` — бросающая работа.
    /// - Output: результат `body` или nil, если она бросила ошибку.
    /// - What: выполняет `body`; при ошибке пишет строку с контекстом и
    ///   ошибкой через `reportFailure` и возвращает nil — вызывающий
    ///   продолжает как раньше, но ошибка больше не исчезает молча.
    /// - Dependencies: `reportFailure`.
    @discardableResult
    package static func attempt<T>(
        _ context: @autoclosure () -> String,
        _ body: () throws -> T
    ) -> T? {
        do {
            return try body()
        } catch {
            reportFailure(context(), error: error)
            return nil
        }
    }

    /// Асинхронный вариант `attempt` для `await`-работы.
    ///
    /// - Input: контекст, асинхронная работа и изоляция вызывающего по умолчанию.
    /// - Output: результат `body` или nil при ошибке.
    /// - What: то же, что `attempt`, но ждёт `body` на акторе вызывающего; ошибка уходит в лог.
    /// - Dependencies: `reportFailure`.
    @discardableResult
    package static func attemptAsync<T>(
        _ context: @autoclosure () -> String,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async -> T? {
        do {
            return try await body()
        } catch {
            reportFailure(context(), error: error)
            return nil
        }
    }

    /// Пишет строку о проглоченной ошибке: в `failureSink`, если он задан, иначе в файл.
    ///
    /// - Input: контекст операции и пойманная ошибка.
    /// - Output: нет (побочный эффект — строка в логе).
    /// - What: общий путь для `attempt` и ручных `do/catch`, которые
    ///   продолжают работу после ошибки, — формат строки один.
    /// - Dependencies: `failureLine`, `failureSink`, `append`.
    package static func reportFailure(_ context: String, error: Error) {
        let line = failureLine(context: context, error: error)
        if let sink = failureSink {
            sink(line)
        } else {
            append(line)
        }
    }

    /// Текст строки лога о проглоченной ошибке.
    ///
    /// - Input: контекст операции и ошибка.
    /// - Output: строка вида `⚠️ <context> failed: <error>`.
    /// - What: чистая функция формата, чтобы тесты и grep по логу опирались на одно.
    /// - Dependencies: нет.
    package static func failureLine(context: String, error: Error) -> String {
        "⚠️ \(context) failed: \(error)"
    }

    /// Тестируемый шов записи общего лога.
    ///
    /// - Input: сообщение, файл, порог ротации, время записи и общий бюджет
    ///   (nil — бюджет папки логов приложения, в которой лежит файл).
    /// - Output: нет (побочный эффект — запись в файл).
    /// - What: форматирует одну строку и передаёт её общему `LogFile`.
    /// - Dependencies: `LogFile.append`.
    package static func append(_ message: String, to url: URL, maxBytes: UInt64, now: Date,
                               budget: LogBudget? = nil) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: now))] \(message)\n"
        LogFile.append(line, to: url, maxBytes: maxBytes, budget: budget)
    }
}

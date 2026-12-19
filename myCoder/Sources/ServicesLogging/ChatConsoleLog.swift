import Foundation

import MyCoderCore

/// Консоль чата (owner 2026-12-15): каждое действие хода — запрос к модели,
/// ответ, повтор с ошибкой, вызов инструмента, одобрение — одной короткой
/// строкой. Тела запросов и ответов сюда НЕ пишутся: многомегабайтные
/// повторы контекста забили бы консоль; вместо тела — размеры.
///
/// Строки идут в `GenerationLogStore` (живая консоль в UI) и дописываются в
/// файл `~/.mycoder/logs/chats/<sessionID>.log`, чтобы лог пережил перезапуск.
package enum ChatConsoleLog {

    /// Максимум символов одной строки консоли.
    package static let maxLineLength = 400

    /// - Input: произвольный текст события.
    /// - Output: одна строка не длиннее `maxLineLength` с пометкой обрезки,
    ///   без значений ключей (маскирует `SecretRedactor`).
    /// - What: переводы строк → « ⏎ », табы → пробел, секреты маскируются,
    ///   хвост обрезается.
    /// - Dependencies: `SecretRedactor`.
    package static func sanitize(_ text: String) -> String {
        let secretFree = SecretRedactor.redact(text)
        let flat = secretFree
            .replacingOccurrences(of: "\r\n", with: " ⏎ ")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\r", with: " ⏎ ")
            .replacingOccurrences(of: "\t", with: " ")
        guard flat.count > maxLineLength else { return flat }
        let dropped = flat.count - maxLineLength
        return String(flat.prefix(maxLineLength)) + " …(+\(dropped))"
    }

    /// - Input: тело ответа провайдера с ошибкой.
    /// - Output: `error.message`, строковый `error` или `detail`; nil — не JSON.
    /// - What: чистый разбор JSON.
    /// - Dependencies: Foundation.
    package static func providerMessage(in body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        if let error = json["error"] as? String { return error }
        return json["detail"] as? String
    }

    /// - Input: id сессии (nil — событие вне чата, игнорируется) и текст.
    /// - Output: none.
    /// - What: строка уходит в живую консоль и в файл чата.
    /// - Dependencies: `GenerationLogStore`, `ChatConsoleFileSink`.
    package static func record(_ sessionID: String?, _ text: String) async {
        guard let sessionID, !sessionID.isEmpty else { return }
        let line = sanitize(text)
        await ChatConsoleFileSink.shared.append(sessionID: sessionID, line: line, date: Date())
        await GenerationLogStore.record(sessionID, line)
    }
}

/// Файловый хвост консоли чата: одна строка на событие, дописывание в конец.
/// Актор сериализует записи: события приходят из параллельных задач, а
/// изменяемого состояния вне изоляции актора нет (книга, п. 4.2).
package actor ChatConsoleFileSink {
    package static let shared = appLogs(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)

    /// - Input: домашний каталог для журнала (в тесте — синтетический).
    /// - Output: файловый приёмник с прежним путём и бюджетом.
    /// - What: стандартный путь задаётся в одном месте.
    /// - Dependencies: MyCoderPaths.logsDir.
    package static func appLogs(homeDirectory: URL) -> ChatConsoleFileSink {
        ChatConsoleFileSink(directory: MyCoderPaths.logsDir(homeDirectory: homeDirectory)
            .appendingPathComponent("chats", isDirectory: true))
    }

    /// Папка логов чата. Неизменяемая и Sendable, поэтому доступна без
    /// изоляции актора (тесты читают путь напрямую).
    package nonisolated let directory: URL
    private let maxBytes: UInt64
    private let archiveCount: Int
    /// Общий бюджет журналов; nil — папка логов приложения, в которой лежит
    /// `directory` (книга, п. 5.2).
    private let budget: LogBudget?
    /// Сколько строк этот экземпляр (то есть текущий запуск приложения)
    /// дописал в файл каждого чата: хвост файла минус они — строки прошлых
    /// запусков (книга, п. 7.2). Ключ — имя файла лога.
    private var linesWrittenThisRun: [String: Int] = [:]

    /// - Input: папка логов чатов, порог ротации файла, число архивов и
    ///   общий бюджет (nil — бюджет папки логов приложения).
    /// - Output: приёмник строк консоли.
    /// - What: запоминает настройки записи; файлы создаются при первой строке.
    /// - Dependencies: `LogFile`.
    package init(
        directory: URL,
        maxBytes: UInt64 = LogFile.maxBytes,
        archiveCount: Int = LogFile.archiveCount,
        budget: LogBudget? = nil
    ) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.archiveCount = archiveCount
        self.budget = budget
    }

    /// - Input: id сессии.
    /// - Output: файл лога чата `<папка>/<id>.log` или nil, если в id нет
    ///   допустимых символов.
    /// - What: id очищается до букв, цифр и «-», чтобы путь не вышел из папки.
    /// - Dependencies: `directory`.
    package nonisolated func logURL(sessionID: String) -> URL? {
        let safeID = sessionID.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        guard !safeID.isEmpty else { return nil }
        return directory.appendingPathComponent("\(safeID).log")
    }

    /// - Input: id сессии, строка, момент события.
    /// - Output: none (ошибки диска не роняют чат — консоль вспомогательная).
    /// - What: создаёт папку при необходимости, дописывает `штамп строка\n`
    ///   и считает записанные строки текущего запуска.
    /// - Dependencies: `GenerationLogLogic.stamp`, `logURL`, `LogFile`.
    package func append(sessionID: String, line: String, date: Date) {
        guard let url = logURL(sessionID: sessionID) else { return }
        let formatted = "\(GenerationLogLogic.stamp(date)) \(line)\n"
        do {
            try LogFile.appendThrowing(formatted, to: url, maxBytes: maxBytes,
                                       archiveCount: archiveCount, budget: budget)
            let written = formatted.utf8.reduce(into: 0) { count, byte in if byte == 0x0A { count += 1 } }
            linesWrittenThisRun[url.lastPathComponent, default: 0] += written
        } catch {
            // Консоль вспомогательная: ошибка диска не роняет чат, а строка,
            // которой нет в файле, не считается строкой текущего запуска.
        }
    }

    /// - Input: id сессии, сколько строк прошлых запусков нужно, размер
    ///   порции чтения.
    /// - Output: до `maxLines` последних строк, записанных ДО этого запуска,
    ///   и число прочитанных байт.
    /// - What: читает с конца текущий файл и, только если строк не хватило,
    ///   его предшественника `.1` после ротации; строки текущего запуска
    ///   (их счётчик ведёт `append`) отбрасываются. Выполняется на акторе —
    ///   не на главном потоке и не посреди дописывания строки.
    /// - Dependencies: `logURL`, `LogTail`.
    package func previousRunLines(sessionID: String, maxLines: Int,
                                  chunkSize: Int = LogTail.defaultChunkSize) throws -> LogTail.Result {
        guard maxLines > 0, let url = logURL(sessionID: sessionID) else { return LogTail.Result(lines: [], bytesRead: 0) }
        let skip = linesWrittenThisRun[url.lastPathComponent] ?? 0
        let tail = try LogTail.read(files: [url, url.appendingPathExtension("1")],
                                    maxLines: maxLines + skip, chunkSize: chunkSize)
        return LogTail.Result(lines: Array(tail.lines.dropLast(skip)), bytesRead: tail.bytesRead)
    }

    /// - Input: none. - Output: none.
    /// - What: записи уже сериализованы актором; метод оставлен для тестов,
    ///   которые ждут завершения предыдущих await-вызовов.
    /// - Dependencies: изоляция актора.
    package func flush() {}
}

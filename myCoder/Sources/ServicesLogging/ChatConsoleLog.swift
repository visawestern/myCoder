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
    package static let shared = ChatConsoleFileSink(
        directory: MyCoderPaths.appDir(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("logs/chats", isDirectory: true)
    )

    package let directory: URL
    private let maxBytes: UInt64
    private let archiveCount: Int

    package init(
        directory: URL,
        maxBytes: UInt64 = LogFile.maxBytes,
        archiveCount: Int = LogFile.archiveCount
    ) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.archiveCount = archiveCount
    }

    /// - Input: id сессии, строка, момент события.
    /// - Output: none (ошибки диска не роняют чат — консоль вспомогательная).
    /// - What: создаёт папку при необходимости и дописывает `штамп строка\n`.
    /// - Dependencies: `GenerationLogLogic.stamp`, FileManager, `LogFile`.
    package func append(sessionID: String, line: String, date: Date) {
        let safeID = sessionID.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        guard !safeID.isEmpty else { return }
        let url = directory.appendingPathComponent("\(safeID).log")
        let formatted = "\(GenerationLogLogic.stamp(date)) \(line)\n"
        LogFile.append(formatted, to: url, maxBytes: maxBytes, archiveCount: archiveCount)
    }

    /// - Input: none. - Output: none.
    /// - What: записи уже сериализованы актором; метод оставлен для тестов,
    ///   которые ждут завершения предыдущих await-вызовов.
    /// - Dependencies: изоляция актора.
    package func flush() {}
}

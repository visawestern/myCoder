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
    /// - Output: одна строка не длиннее `maxLineLength` с пометкой обрезки.
    /// - What: переводы строк → « ⏎ », табы → пробел, хвост обрезается.
    /// - Dependencies: нет.
    package static func sanitize(_ text: String) -> String {
        let flat = text
            .replacingOccurrences(of: "\r\n", with: " ⏎ ")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\r", with: " ⏎ ")
            .replacingOccurrences(of: "\t", with: " ")
        guard flat.count > maxLineLength else { return flat }
        let dropped = flat.count - maxLineLength
        return String(flat.prefix(maxLineLength)) + " …(+\(dropped))"
    }

    /// - Input: ошибка запроса к провайдеру.
    /// - Output: короткий человекочитаемый текст (HTTP-код + `error.message`).
    /// - What: из JSON-тела достаёт `error.message`/`detail`, иначе начало тела.
    /// - Dependencies: `DirectChatError`.
    package static func shortError(_ error: Error) -> String {
        if case DirectChatError.http(let status, let body) = error {
            let message = providerMessage(in: body) ?? String(body.prefix(160))
            return message.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(message)"
        }
        if let local = error as? LocalizedError, let text = local.errorDescription {
            return String(text.prefix(200))
        }
        return String(String(describing: error).prefix(200))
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
        ChatConsoleFileSink.shared.append(sessionID: sessionID, line: line, date: Date())
        await GenerationLogStore.record(sessionID, line)
    }
}

/// Файловый хвост консоли чата: одна строка на событие, дописывание в конец.
/// Сериализован через свою очередь: события приходят из параллельных задач.
package final class ChatConsoleFileSink: @unchecked Sendable {
    package static let shared = ChatConsoleFileSink(
        directory: MyCoderPaths.appDir(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("logs/chats", isDirectory: true)
    )

    // @unchecked Sendable: всё изменяемое состояние трогается только на `queue`.
    private let queue = DispatchQueue(label: "mycoder.chat-console-file")
    package let directory: URL

    package init(directory: URL) {
        self.directory = directory
    }

    /// - Input: id сессии, строка, момент события.
    /// - Output: none (ошибки диска не роняют чат — консоль вспомогательная).
    /// - What: создаёт папку при необходимости и дописывает `штамп строка\n`.
    /// - Dependencies: `GenerationLogLogic.stamp`, FileManager.
    package func append(sessionID: String, line: String, date: Date) {
        let safeID = sessionID.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        guard !safeID.isEmpty else { return }
        let url = directory.appendingPathComponent("\(safeID).log")
        let data = Data("\(GenerationLogLogic.stamp(date)) \(line)\n".utf8)
        queue.async { [directory] in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// - Input: none. - Output: none.
    /// - What: дождаться записи всех поставленных строк (для тестов).
    /// - Dependencies: `queue`.
    package func flush() {
        queue.sync {}
    }
}

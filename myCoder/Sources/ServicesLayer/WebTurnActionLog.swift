import Foundation

import MyCoderCore

/// Журнал действий, уже исполненных за ход веб-чата (книга, п. 1.8).
///
/// Когда ход переезжает на новую сессию вендора (квота Kimi → «Быстрый»,
/// предел длины сессии), новая модель видит только затравку и запрос.
/// Без перечня сделанного она начинает задачу сначала и повторяет уже
/// выполненные записи файлов и команды. Журнал даёт затравке короткий
/// список «уже сделано — не повторять».
package struct WebTurnActionLog: Equatable {

    /// Одно исполненное действие: инструмент, ключевые аргументы, начало результата.
    package struct Entry: Equatable {
        package let tool: String
        package let arguments: String
        package let result: String
    }

    /// Сколько последних действий попадает в затравку.
    package static let maxEntries = 40
    private static let maxArgumentValue = 80
    private static let maxResult = 120

    package private(set) var entries: [Entry] = []
    /// Сколько действий не поместилось в `maxEntries` (самые ранние).
    package private(set) var dropped = 0

    package init() {}

    /// - Input: исполненный вызов и его результат.
    /// - Output: нет.
    /// - What: запоминает действие кратко: аргументы по ключу в порядке
    ///   имён, каждое значение и результат обрезаны, переводы строк убраны;
    ///   сверх `maxEntries` самые ранние вытесняются и считаются в `dropped`.
    /// - Dependencies: нет.
    package mutating func record(_ call: WebToolCall, result: String) {
        let arguments = call.arguments.keys.sorted()
            .filter { !$0.hasPrefix("__") }
            .map { "\($0): \(Self.oneLine(call.arguments[$0] ?? "", limit: Self.maxArgumentValue))" }
            .joined(separator: ", ")
        entries.append(Entry(tool: call.name, arguments: arguments,
                             result: Self.oneLine(result, limit: Self.maxResult)))
        if entries.count > Self.maxEntries {
            entries.removeFirst()
            dropped += 1
        }
    }

    /// - Input: нет.
    /// - Output: блок для затравки новой сессии или nil, если ничего не исполнено.
    /// - What: нумерованный список «инструмент(аргументы) → результат» с
    ///   запретом повторять сделанное; текст для модели, поэтому английский,
    ///   как остальная затравка.
    /// - Dependencies: нет.
    package func carryOver() -> String? {
        guard !entries.isEmpty else { return nil }
        var lines = ["Actions ALREADY EXECUTED in this turn before the session was restarted. "
            + "Their effects are already applied on the user's machine: do NOT repeat them; "
            + "continue the task from where they left off."]
        if dropped > 0 { lines.append("(\(dropped) earlier actions are not listed.)") }
        for (index, entry) in entries.enumerated() {
            lines.append("\(index + 1). \(entry.tool)(\(entry.arguments)) → \(entry.result)")
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: текст и предел длины.
    /// - Output: одна строка не длиннее `limit` (+ «…»).
    /// - What: переводы строк и повторные пробелы сжаты в один пробел.
    /// - Dependencies: нет.
    private static func oneLine(_ text: String, limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}

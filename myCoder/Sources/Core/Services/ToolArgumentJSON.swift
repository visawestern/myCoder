import Foundation

/// Аргументы вызова инструмента из JSON модели строками (книга, п. 3.3).
///
/// Рантайм инструментов принимает аргументы строками (`WebToolCall`). Модель
/// присылает их объектом JSON — в нативном вызове, в текстовом диалекте или
/// строкой с JSON внутри. Здесь одно правило для всех путей: строка как есть,
/// число и логическое — текстом, объект и массив — JSON (не OpenStep), null —
/// аргумент отсутствует.
package enum ToolArgumentJSON {
    /// - Input: объект аргументов.
    /// - Output: аргументы строками; значения null отброшены.
    /// - What: одно приведение для нативных вызовов и текстовых диалектов.
    /// - Dependencies: `JSONValue.argumentText`.
    package static func strings(from object: [String: JSONValue]) -> [String: String] {
        object.compactMapValues(\.argumentText)
    }

    /// - Input: текст JSON.
    /// - Output: аргументы строками или nil, если текст — не JSON-объект.
    /// - What: незакрытый или битый JSON — не аргументы, а повод искать дальше.
    /// - Dependencies: `JSONValue.parsedIfJSON`, `strings(from:)`.
    package static func strings(fromJSON text: String) -> [String: String]? {
        JSONValue.parsedIfJSON(Data(text.utf8))?.objectValue.map(strings(from:))
    }
}

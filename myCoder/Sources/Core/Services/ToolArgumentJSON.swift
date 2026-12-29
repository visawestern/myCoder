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
    package static func strings(from object: [String: JSONValue], toolName: String? = nil) -> [String: String] {
        if ListDirectoryPathArguments.isListDirectory(toolName) {
            return ListDirectoryPathArguments.project(object)
        }
        return object.compactMapValues(\.argumentText)
    }

    /// - Input: текст JSON.
    /// - Output: аргументы строками или nil, если текст — не JSON-объект.
    /// - What: незакрытый или битый JSON — не аргументы, а повод искать дальше.
    /// - Dependencies: `JSONValue.parsedIfJSON`, `strings(from:)`.
    package static func strings(fromJSON text: String, toolName: String? = nil) -> [String: String]? {
        let strict = ListDirectoryPathArguments.isListDirectory(toolName)
        let source = strict ? ListDirectoryPathArguments.normalizeJSONSpacing(text) : text
        if strict, ListDirectoryPathArguments.hasRepeatedPathKey(inJSON: source) {
            return [ListDirectoryPathArguments.invalidMarker: "1"]
        }
        let obj = JSONValue.parsedIfJSON(Data(source.utf8))?.objectValue
        if let obj { return strings(from: obj, toolName: toolName) }
        return ListDirectoryPathArguments.isListDirectory(toolName)
            ? [ListDirectoryPathArguments.invalidMarker: "1"] : nil
    }
}

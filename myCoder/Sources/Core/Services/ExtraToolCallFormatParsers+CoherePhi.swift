import Foundation

/// Фаза 2: Cohere Command ACTION-JSON и Phi functools-форматы
/// (эталоны — парсеры vLLM cohere_command / phi4_mini_json).
extension ExtraToolCallFormatParsers {

    /// - Input: сырой ответ модели.
    /// - Output: вызовы из `<|START_ACTION|>…<|END_ACTION|>` блоков Cohere.
    /// - What: тело блока — JSON-список или одиночный объект `{"tool_name": …, "parameters": {…}}` (допустимы имена name/arguments).
    /// - Dependencies: `WebToolProtocolEmulator.jsonScalarString`.
    package static func parseCohereActionCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<|START_ACTION|>") else { return [] }
        var calls: [WebToolCall] = []
        var cursor = text.startIndex
        while let open = text.range(of: "<|START_ACTION|>", range: cursor..<text.endIndex) {
            cursor = open.upperBound
            guard let close = text.range(of: "<|END_ACTION|>", range: cursor..<text.endIndex) else { break }
            let body = String(text[cursor..<close.lowerBound])
            cursor = close.upperBound
            calls.append(contentsOf: cohereCalls(inBody: body))
        }
        return calls
    }

    /// - Input: тело Cohere ACTION-блока.
    /// - Output: вызовы из JSON-списка или одиночного объекта.
    /// - What: декодирует `tool_name`/`parameters` (и алиасы name/arguments) каждого элемента.
    /// - Dependencies: `WebToolProtocolEmulator.jsonScalarString`.
    package static func cohereCalls(inBody body: String) -> [WebToolCall] {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let objects: [JSONValue]
        switch JSONValue.parsedIfJSON(Data(trimmed.utf8)) {
        case .array(let items)? where items.allSatisfy({ $0.objectValue != nil }): objects = items
        case .object(let single)?: objects = [.object(single)]
        default: return []
        }
        let originals = ListDirectoryPathArguments.rawBatchElements(trimmed)
        return objects.enumerated().compactMap { index, object in
            guard let name = object["tool_name"]?.stringValue ?? object["name"]?.stringValue,
                  !name.isEmpty else { return nil }
            let rawArgs = object["parameters"] ?? object["arguments"]
            let raw = originals.flatMap { $0.count == objects.count ? $0[index] : nil }
            let arguments = ListDirectoryPathArguments.refusesRawJSON(raw, toolName: name)
                ? [ListDirectoryPathArguments.invalidMarker: "1"] : cohereArguments(rawArgs, toolName: name)
            return WebToolCall(name: name, arguments: arguments)
        }
    }

    /// - Input: сырое значение parameters/arguments (объект или JSON-строка).
    /// - Output: `[String: String]` аргументов.
    /// - What: объект скаляризуется как в остальных диалектах; строка пробуется как вложенный JSON.
    /// - Dependencies: `ToolArgumentJSON`.
    package static func cohereArguments(_ raw: JSONValue?, toolName: String? = nil) -> [String: String] {
        switch raw {
        case .object(let object)?: return ToolArgumentJSON.strings(from: object, toolName: toolName)
        case .string(let text)?: return ToolArgumentJSON.strings(fromJSON: text, toolName: toolName) ?? [:]
        case nil: return [:]
        default:
            return ListDirectoryPathArguments.isListDirectory(toolName)
                ? [ListDirectoryPathArguments.invalidMarker: "1"] : [:]
        }
    }

    /// - Input: сырой ответ модели.
    /// - Output: вызовы из Phi-формы `functools[{…}, …]`.
    /// - What: балансированным сканом находит границу списка (скобки в строках не считаются), декодирует JSON-массив элементов с name/arguments|parameters.
    /// - Dependencies: `WebToolProtocolEmulator.jsonScalarString`.
    package static func parsePhiFunctoolsCalls(from text: String) -> [WebToolCall] {
        guard text.contains("functools[") else { return [] }
        var calls: [WebToolCall] = []
        var cursor = text.startIndex
        while let open = text.range(of: "functools[", range: cursor..<text.endIndex) {
            guard let (inner, next) = balancedBracketContent(in: text, from: open.upperBound) else { break }
            cursor = next
            let jsonText = "[" + inner + "]"
            guard let array = JSONValue.parsedIfJSON(Data(jsonText.utf8))?.arrayValue,
                  array.allSatisfy({ $0.objectValue != nil }) else { continue }
            let originals = ListDirectoryPathArguments.rawBatchElements(jsonText)
            for (index, object) in array.enumerated() {
                guard let name = object["name"]?.stringValue, !name.isEmpty else { continue }
                let rawArgs = object["arguments"] ?? object["parameters"]
                let raw = originals.flatMap { $0.count == array.count ? $0[index] : nil }
                let arguments = ListDirectoryPathArguments.refusesRawJSON(raw, toolName: name)
                    ? [ListDirectoryPathArguments.invalidMarker: "1"] : cohereArguments(rawArgs, toolName: name)
                calls.append(WebToolCall(name: name, arguments: arguments))
            }
        }
        return calls
    }

    /// - Input: текст и индекс сразу после открывающей `[`.
    /// - Output: содержимое до парной `]` и индекс после неё, nil при разбалансировке.
    /// - What: учитывает вложенные скобки и JSON-строки с экранированием.
    /// - Dependencies: none.
    package static func balancedBracketContent(in text: String, from start: String.Index) -> (String, String.Index)? {
        var depth = 1
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let ch = text[index]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "[" { depth += 1 }
                else if ch == "]" {
                    depth -= 1
                    if depth == 0 {
                        return (String(text[start..<index]), text.index(after: index))
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }
}

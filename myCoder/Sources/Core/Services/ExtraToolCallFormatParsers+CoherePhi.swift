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
        guard let data = trimmed.data(using: .utf8) else { return [] }
        let objects: [[String: Any]]
        if let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            objects = array
        } else if let single = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            objects = [single]
        } else {
            return []
        }
        return objects.compactMap { object in
            guard let name = (object["tool_name"] as? String) ?? (object["name"] as? String),
                  !name.isEmpty else { return nil }
            let rawArgs = object["parameters"] ?? object["arguments"]
            return WebToolCall(name: name, arguments: cohereArguments(rawArgs))
        }
    }

    /// - Input: сырое значение parameters/arguments (объект или JSON-строка).
    /// - Output: `[String: String]` аргументов.
    /// - What: объект скаляризуется как в остальных диалектах; строка пробуется как вложенный JSON.
    /// - Dependencies: `WebToolProtocolEmulator.jsonScalarString`.
    package static func cohereArguments(_ raw: Any?) -> [String: String] {
        if let dict = raw as? [String: Any] {
            return dict.mapValues(WebToolProtocolEmulator.jsonScalarString)
        }
        if let text = raw as? String,
           let data = text.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dict.mapValues(WebToolProtocolEmulator.jsonScalarString)
        }
        return [:]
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
            guard let data = jsonText.data(using: .utf8),
                  let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            for object in array {
                guard let name = object["name"] as? String, !name.isEmpty else { continue }
                let rawArgs = object["arguments"] ?? object["parameters"]
                calls.append(WebToolCall(name: name, arguments: cohereArguments(rawArgs)))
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

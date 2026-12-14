import Foundation

/// Фаза 2 (матрица диалектов): Kimi K2 спецтокены и Hermes-2-Pro
/// `<tool_call>{json}</tool_call>` как отдельные конформные парсеры.
///
/// До этого Kimi-разметка не разбиралась вовсе (модель упиралась в сырой
/// текст), а Hermes-Pro ловился только случайно — unfenced-сканером, и
/// только когда других вызовов не было.
extension ExtraToolCallFormatParsers {

    /// - Input: сырой ответ модели.
    /// - Output: вызовы из Kimi-секций `tool_call_begin … argument_begin {json} tool_call_end`.
    /// - What: вытаскивает имя из заголовка (срезает `functions.` и суффикс `:N`/`:call_id`), аргументы декодирует как JSON-объект.
    /// - Dependencies: `WebToolProtocolEmulator.jsonScalarString`.
    package static func parseKimiK2Calls(from text: String) -> [WebToolCall] {
        guard text.contains("<|tool_call_begin|>") else { return [] }
        var calls: [WebToolCall] = []
        var cursor = text.startIndex
        while let headerStart = text.range(of: "<|tool_call_begin|>", range: cursor..<text.endIndex) {
            cursor = headerStart.upperBound
            guard let argsMarker = text.range(
                of: "<|tool_call_argument_begin|>", range: cursor..<text.endIndex) else { break }
            let rawName = String(text[cursor..<argsMarker.lowerBound])
            cursor = argsMarker.upperBound
            guard let endMarker = text.range(
                of: "<|tool_call_end|>", range: cursor..<text.endIndex) else { break }
            let jsonText = String(text[cursor..<endMarker.lowerBound])
            cursor = endMarker.upperBound
            let name = kimiToolName(rawName)
            guard !name.isEmpty,
                  let args = kimiArguments(jsonText) else { continue }
            calls.append(WebToolCall(name: name, arguments: args))
        }
        return calls
    }

    /// - Input: заголовок Kimi-вызова (`functions.read_file:0`, `read_file:call_x`, …).
    /// - Output: чистое имя инструмента.
    /// - What: срезает префикс пространства имён и суффикс индекса/айди после первого `:`.
    /// - Dependencies: none.
    package static func kimiToolName(_ rawHeader: String) -> String {
        var name = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("functions.") {
            name = String(name.dropFirst("functions.".count))
        }
        if let colon = name.firstIndex(of: ":") {
            name = String(name[..<colon])
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// - Input: JSON-текст аргументов Kimi-вызова.
    /// - Output: `[String: String]` аргументы, nil при битом JSON.
    /// - What: декодирует JSON-объект тем же скаляризатором, что и остальные диалекты.
    /// - Dependencies: `WebToolProtocolEmulator.jsonScalarString`.
    package static func kimiArguments(_ jsonText: String) -> [String: String]? {
        guard let data = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
            .data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var args: [String: String] = [:]
        for (key, value) in object {
            args[key] = WebToolProtocolEmulator.jsonScalarString(value)
        }
        return args
    }

    /// - Input: сырой ответ модели.
    /// - Output: вызовы из Hermes-Pro блоков `<tool_call>{…}</tool_call>`.
    /// - What: балансированным сканом находит JSON-объект внутри каждого блока (вложенные аргументы не рвут границу) и разбирает его как единый вызов, включая arguments-строкой.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`, `parseSingleCall`.
    package static func parseHermesProCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<tool_call>") || text.contains("<tool_call ") else { return [] }
        var calls: [WebToolCall] = []
        var cursor = text.startIndex
        while let open = text.range(of: "<tool_call", range: cursor..<text.endIndex) {
            guard let tagEnd = text[open.lowerBound...].firstIndex(of: ">") else { break }
            cursor = text.index(after: tagEnd)
            guard let brace = text[cursor..<text.endIndex].firstIndex(of: "{") else { break }
            // Блок без JSON (например Hermes name/args форма) — пропустить его,
            // не теряя следующие блоки.
            let closeTag = text.range(of: "</tool_call>", range: cursor..<text.endIndex)
            if let closeTag, closeTag.lowerBound < brace {
                cursor = closeTag.upperBound
                continue
            }
            guard let (object, next) = WebToolProtocolEmulator.balancedJSONObject(
                in: text, from: brace) else { break }
            cursor = next
            if let call = WebToolProtocolEmulator.parseSingleCall(object) {
                calls.append(call)
            }
        }
        return calls
    }
}

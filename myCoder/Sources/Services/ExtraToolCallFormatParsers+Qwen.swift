import Foundation

/// Qwen-специфичные диалекты и допуски (owner 2026-12-12: «все ли диалекты
/// подключены, особенно для всяких Qwen, которые пишут что попало»).
///
/// 1. Qwen-Agent (Qwen2/2.5 «нативный» шаблон без tool-calling API):
///    `✿FUNCTION✿: name` + `✿ARGS✿: {json}` (+ выдуманный `✿RESULT✿`).
/// 2. OpenAI-обёртка, которую Qwen печатает текстом в content:
///    `{"type":"function","function":{"name":…,"arguments":"{…}"}}` —
///    разворачивается в `decodeSingleCall` через `QwenCallShapeLogic`.
/// 3. Допуски Qwen3-Coder для `<function=…><parameter=…>` (потерянные
///    `</parameter>`/`</function>`) — в `parseGLMFunctionCalls`, правило
///    безопасности для незакрытого блока — `GLMParameterLogic`.
extension ExtraToolCallFormatParsers {

    /// Разбор вызовов Qwen-Agent `✿FUNCTION✿: name ✿ARGS✿: {json}`.
    ///
    /// - Input: `text` — ответ модели.
    /// - Output: вызовы в порядке документа; неизвестные имена и
    ///   незакрытый (обрезанный) JSON пропускаются.
    /// - What: после маркера `✿ARGS✿` берётся сбалансированный JSON-объект.
    /// - Dependencies: `canonicalToolName`, `balancedJSONRange`,
    ///   `jsonScalarString`.
    static func parseQwenAgentCalls(from text: String) -> [WebToolCall] {
        guard text.contains("✿FUNCTION✿") else { return [] }
        guard let regex = try? NSRegularExpression(
            pattern: "✿FUNCTION✿\\s*[:：]?\\s*([A-Za-z_][A-Za-z0-9_.-]*)\\s*✿ARGS✿\\s*[:：]?\\s*") else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 2 {
            let rawName = scanner.substring(with: match.range(at: 1))
            guard let canonical = WebToolProtocolEmulator.canonicalToolName(rawName),
                  let matchRange = Range(match.range, in: text),
                  matchRange.upperBound < text.endIndex,
                  text[matchRange.upperBound] == "{",
                  let jsonRange = balancedJSONRange(in: text, from: matchRange.upperBound) else {
                continue
            }
            let arguments = QwenCallShapeLogic.argumentStrings(fromJSON: String(text[jsonRange]))
            calls.append(WebToolCall(name: canonical, arguments: arguments))
        }
        return calls
    }
}

/// Форма JSON-вызовов, которую Qwen печатает текстом.
enum QwenCallShapeLogic {

    /// Развернуть OpenAI-обёртку `{"type":"function","function":{…}}`.
    ///
    /// - Input: декодированный JSON-объект вызова.
    /// - Output: внутренний объект `function`, если у внешнего нет `name`,
    ///   иначе сам объект.
    /// - What: Qwen (и OpenAI-совместимые прокси) печатают сырой
    ///   элемент `tool_calls[]` в content; без разворота вызов терялся.
    /// - Dependencies: нет.
    static func unwrapped(_ object: [String: Any]) -> [String: Any] {
        guard object["name"] == nil,
              let inner = object["function"] as? [String: Any],
              inner["name"] is String else { return object }
        return inner
    }

    /// Аргументы из JSON-объекта строками.
    ///
    /// - Input: `json` — текст JSON-объекта аргументов.
    /// - Output: словарь «ключ → строка» (вложенные значения — JSON);
    ///   пустой при нечитаемом JSON.
    /// - What: `JSONSerialization` + `jsonScalarString`.
    /// - Dependencies: `WebToolProtocolEmulator.jsonScalarString`.
    static func argumentStrings(fromJSON json: String) -> [String: String] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var args: [String: String] = [:]
        for (key, value) in object {
            args[key] = WebToolProtocolEmulator.jsonScalarString(value)
        }
        return args
    }
}

/// Правило безопасности для незакрытого `<function=…>` блока.
enum GLMParameterLogic {

    /// Закрыт ли последний параметр блока.
    ///
    /// - Input: `body` — тело блока после `<function=NAME>`.
    /// - Output: true, если есть хотя бы один параметр и последний
    ///   закрыт `</parameter>`.
    /// - What: незакрытый `</function>` в конце ответа бывает и забывчивостью
    ///   модели, и обрывом стрима; исполняем только первый случай — иначе
    ///   write_file записал бы обрезанный файл.
    /// - Dependencies: нет.
    static func allParametersClosed(in body: String) -> Bool {
        guard let last = body.range(of: "<parameter=", options: .backwards) else { return false }
        return body.range(
            of: "</parameter\\s*>",
            options: .regularExpression,
            range: last.upperBound..<body.endIndex
        ) != nil
    }
}

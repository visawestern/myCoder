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
    package static func parseQwenAgentCalls(from text: String) -> [WebToolCall] {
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
            let arguments = QwenCallShapeLogic.argumentStrings(fromJSON: String(text[jsonRange]), toolName: canonical)
            calls.append(WebToolCall(name: canonical, arguments: arguments))
        }
        return calls
    }
}

/// Форма JSON-вызовов, которую Qwen печатает текстом.
package enum QwenCallShapeLogic {

    /// Развернуть OpenAI-обёртку `{"type":"function","function":{…}}`.
    ///
    /// - Input: декодированный JSON-объект вызова.
    /// - Output: внутренний объект `function`, если у внешнего нет `name`,
    ///   иначе сам объект.
    /// - What: Qwen (и OpenAI-совместимые прокси) печатают сырой
    ///   элемент `tool_calls[]` в content; без разворота вызов терялся.
    /// - Dependencies: нет.
    package static func unwrapped(_ object: [String: JSONValue]) -> [String: JSONValue] {
        guard object["name"] == nil,
              let inner = object["function"]?.objectValue,
              inner["name"]?.stringValue != nil else { return object }
        return inner
    }

    /// Аргументы из JSON-объекта строками.
    ///
    /// - Input: `json` — текст JSON-объекта аргументов.
    /// - Output: словарь «ключ → строка» (вложенные значения — JSON);
    ///   пустой при нечитаемом JSON.
    /// - What: `JSONSerialization` + `jsonScalarString`.
    /// - Dependencies: `ToolArgumentJSON.strings(fromJSON:)`.
    package static func argumentStrings(fromJSON json: String, toolName: String? = nil) -> [String: String] {
        ToolArgumentJSON.strings(fromJSON: json, toolName: toolName) ?? [:]
    }
}

/// Правило безопасности для незакрытого `<function=…>` блока.
package enum GLMParameterLogic {

    /// Закрыт ли последний параметр блока.
    ///
    /// - Input: `body` — тело блока после `<function=NAME>`.
    /// - Output: true, если есть хотя бы один параметр и последний
    ///   закрыт `</parameter>`.
    /// - What: незакрытый `</function>` в конце ответа бывает и забывчивостью
    ///   модели, и обрывом стрима; исполняем только первый случай — иначе
    ///   write_file записал бы обрезанный файл.
    /// - Dependencies: нет.
    package static func allParametersClosed(in body: String) -> Bool {
        guard let last = body.range(of: "<parameter=", options: .backwards) else { return false }
        return body.range(
            of: "</parameter\\s*>",
            options: .regularExpression,
            range: last.upperBound..<body.endIndex
        ) != nil
    }
}

extension ExtraToolCallFormatParsers {

    /// Вариант из живого чата aqua (owner 2026-12-13): имя инструмента идёт
    /// ПЕРВЫМ параметром внутри голого `<tool_call>`:
    /// `<tool_call><parameter=run_command><parameter=command>…</tool_call>`
    /// (без `<function=NAME>` и часто без закрывающих `</parameter>`).
    ///
    /// - Input: `text` — ответ модели.
    /// - Output: вызовы, у которых первый параметр канонизируется в
    ///   известный инструмент; остальные параметры — аргументы.
    /// - What: блоки с `<function=` пропускаются (их ведёт GLM-парсер);
    ///   значение параметра заканчивается на следующем `<parameter=`,
    ///   `</parameter>`, `</tool_call>` или конце текста.
    /// - Dependencies: `canonicalToolName`.
    package static func parseQwenParameterNameCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<tool_call"), text.contains("<parameter=") else { return [] }
        guard let blockRegex = try? NSRegularExpression(
            pattern: "<tool_call\\b[^>]*>([\\s\\S]*?)(</tool_call\\s*>|(?=<tool_call\\b)|\\z)",
            options: [.caseInsensitive]) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in blockRegex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let body = scanner.substring(with: match.range(at: 1))
            if body.contains("<function=") { continue }
            let pairs = qwenParameterPairs(in: body)
            guard let first = pairs.first,
                  let canonical = WebToolProtocolEmulator.canonicalToolName(first.key) else { continue }
            var arguments: [String: String] = [:]
            for pair in pairs.dropFirst() {
                let strictPath = ListDirectoryPathArguments.isListDirectory(canonical)
                ListDirectoryPathArguments.record(strictPath && ListDirectoryPathArguments.isPathAlias(pair.key)
                    ? pair.rawValue : pair.value, for: pair.key, in: &arguments, strictPath: strictPath)
            }
            calls.append(WebToolCall(name: canonical, arguments: arguments))
        }
        return calls
    }

    /// - Input: `body` — тело блока `<tool_call>`.
    /// - Output: пары (имя, значение) параметров.
    /// - What: режет параметры по следующим тегам.
    /// - Dependencies: нет
    private static func qwenParameterPairs(in body: String) -> [(key: String, value: String, rawValue: String)] {
        guard let regex = try? NSRegularExpression(
            pattern: "<parameter=\\s*([A-Za-z_][A-Za-z0-9_.-]*)\\s*>([\\s\\S]*?)(?:</parameter\\s*>|(?=<parameter=)|</tool_call\\s*>|\\z)") else { return [] }
        let scanner = body as NSString
        var pairs: [(key: String, value: String, rawValue: String)] = []
        for match in regex.matches(in: body, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let key = scanner.substring(with: match.range(at: 1))
            let rawValue = scanner.substring(with: match.range(at: 2))
            let newlineTrimmed = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
            let value = newlineTrimmed.contains("\n")
                ? newlineTrimmed
                : newlineTrimmed.trimmingCharacters(in: .whitespaces)
            pairs.append((key: key, value: value, rawValue: rawValue))
        }
        return pairs
    }
}

/// Диалект tool-вызовов по имени модели/провайдера (owner 2026-12-13:
/// «подключать сразу по названию модели», а не перебирать все парсеры).
/// Неизвестная модель — `.unknown`: полный перебор, как раньше.
package enum ToolCallDialect: Equatable {
    case qwen
    case glm
    case kimi
    case deepSeek
    case anthropic
    case mistral
    case hermes
    case unknown

    /// - Input: `modelID`, `providerID`.
    /// - Output: диалект tool-вызовов.
    /// - What: выбирает диалект по подстрокам имени модели/провайдера.
    /// - Dependencies: нет
    package static func resolve(modelID: String, providerID: String) -> ToolCallDialect {
        let haystack = (modelID + " " + providerID).lowercased()
        if haystack.contains("qwen") { return .qwen }
        if haystack.contains("glm") || haystack.contains("chatglm") { return .glm }
        if haystack.contains("kimi") || haystack.contains("moonshot") { return .kimi }
        if haystack.contains("deepseek") { return .deepSeek }
        if haystack.contains("claude") || haystack.contains("anthropic") { return .anthropic }
        if haystack.contains("mistral") || haystack.contains("mixtral") { return .mistral }
        if haystack.contains("hermes") { return .hermes }
        return .unknown
    }
}

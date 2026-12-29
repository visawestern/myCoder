import Foundation

/// Дополнительные реальные форматы вызовов инструментов, которые модели
/// эмитят в тексте ответа помимо наших ```tool-блоков. Каждый парсер —
/// чистая маленькая функция, покрытая тестами (ExtraToolCallFormatParsersTests).
///
/// Покрытые форматы:
/// 1. Anthropic/Claude классический: `<function_calls><invoke name="…">
///    <parameter name="…">v</parameter></invoke></function_calls>` (и одиночные
///    `<invoke>` без обёртки, включая `<antml:invoke>`).
/// 2. Anthropic/Claude новый: `<tool_use name="…"><input>…</input></tool_use>`,
///    где input — либо JSON-объект аргументов, либо `key=value` пары.
/// 3. `<function_call name="…" arguments='{json}'>` и вариант с вложенными
///    `<param name="…">v</param>`.
/// 4. Hermes: `<tool_call><name>…</name><args>{json}</args></tool_call>`
///    (и голый вариант без обёртки).
/// 5. GLM/Qwen: `<function=…><parameter=k>v</parameter></function>`
///    (обёртка `<tool_call>` необязательна).
/// 6. Mistral `[TOOL_CALLS]{json}`, Hermes `<|python_tag|>{json}` и
///    DeepSeek-спецтокены `<｜tool▁call▁begin｜>function<｜tool▁sep｜>…`.
/// 7. Атрибутная форма `<tool_call name="…">{json}</tool_call>`.
/// 8. Gemma: `<start_function_call>call:name{k:<|"|>v<|"|>}<end_function_call>`.
/// 9. Qwen-Agent: `✿FUNCTION✿: name ✿ARGS✿: {json}` (+Qwen-допуски, см.
///    ExtraToolCallFormatParsers+Qwen.swift).
package enum ExtraToolCallFormatParsers {

    /// Все дополнительные форматы сразу. С известной моделью диалект
    /// выбирается по её имени (`ToolCallDialect`): сначала парсеры своего
    /// диалекта, и только если они ничего не нашли — полный перебор.
    /// - Input: `text`, `modelID`, `providerID`.
    /// - Output: все распознанные вызовы инструментов.
    /// - What: сначала диалект модели, иначе полный перебор парсеров.
    /// - Dependencies: `ToolCallDialect`, парсеры диалектов
    package static func parseAll(from text: String, modelID: String = "", providerID: String = "") -> [WebToolCall] {
        let dialect = ToolCallDialect.resolve(modelID: modelID, providerID: providerID)
        if dialect != .unknown {
            let preferred = preferredCalls(for: dialect, from: text)
            if !preferred.isEmpty { return preferred }
        }
        var calls: [WebToolCall] = []
        calls.append(contentsOf: parseAnthropicInvokeCalls(from: text))
        calls.append(contentsOf: parseToolUseCalls(from: text))
        calls.append(contentsOf: parseFunctionCallTagCalls(from: text))
        calls.append(contentsOf: parseErnieToolCalls(from: text))
        calls.append(contentsOf: parseHermesNameArgsCalls(from: text))
        calls.append(contentsOf: parseGLMFunctionCalls(from: text))
        calls.append(contentsOf: parseMarkerJSONCalls(from: text))
        calls.append(contentsOf: parseDeepSeekSpecialTokenCalls(from: text))
        calls.append(contentsOf: parseAttributeToolCallCalls(from: text))
        calls.append(contentsOf: parseGemmaFunctionCalls(from: text))
        calls.append(contentsOf: parseKimiK2Calls(from: text))
        calls.append(contentsOf: parseHermesProCalls(from: text))
        calls.append(contentsOf: parseToolNameJSONCalls(from: text))
        calls.append(contentsOf: parseCohereActionCalls(from: text))
        calls.append(contentsOf: parsePhiFunctoolsCalls(from: text))
        calls.append(contentsOf: parseQwenAgentCalls(from: text))
        calls.append(contentsOf: parseQwenParameterNameCalls(from: text))
        return calls
    }

    /// Парсеры одного диалекта по имени модели (см. `ToolCallDialect`).
    /// - Input: `dialect` — ToolCallDialect, `text` — String
    /// - Output: [WebToolCall]
    /// - What: Парсеры одного диалекта по имени модели (см. `ToolCallDialect`).
    /// - Dependencies: `ToolCallDialect`, `WebToolCall`
    private static func preferredCalls(for dialect: ToolCallDialect, from text: String) -> [WebToolCall] {
        switch dialect {
        case .qwen:
            return parseGLMFunctionCalls(from: text)
                + parseQwenParameterNameCalls(from: text)
                + parseQwenAgentCalls(from: text)
        case .glm:
            return parseGLMFunctionCalls(from: text)
        case .kimi:
            return parseKimiK2Calls(from: text)
        case .deepSeek:
            return parseDeepSeekSpecialTokenCalls(from: text)
        case .anthropic:
            return parseAnthropicInvokeCalls(from: text)
                + parseToolUseCalls(from: text)
        case .mistral:
            return parseMarkerJSONCalls(from: text)
        case .hermes:
            return parseHermesNameArgsCalls(from: text)
                + parseHermesProCalls(from: text)
        case .unknown:
            return []
        }
    }

    // MARK: - ERNIE <ernie:tool_call>…</ernie:tool_call>

    /// Parses `<ernie:tool_call>` wrappers whose body is either JSON
    /// `{"name":…, "args":…}` or inner `<invoke>` tags (deduped downstream).
    /// - Input: `text` — String
    /// - Output: [WebToolCall]
    /// - What: Parses `<ernie:tool_call>` wrappers whose body is either JSON `{"name":…, "args":…}` or inner `<invoke>` tags (deduped downstream).
    /// - Dependencies: `WebToolCall`, `NSRegularExpression`, `WebToolProtocolEmulator.parseSingleCall`
    package static func parseErnieToolCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<ernie:tool_call") else { return [] }
        guard let regex = try? NSRegularExpression(
            pattern: "<ernie:tool_call\\b[^>]*>([\\s\\S]*?)</ernie:tool_call\\s*>",
            options: [.caseInsensitive]) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 2 {
            let body = scanner.substring(with: match.range(at: 1))
            let nested = parseAnthropicInvokeCalls(from: body)
            if !nested.isEmpty {
                calls.append(contentsOf: nested)
            } else if let jsonCall = WebToolProtocolEmulator.parseSingleCall(body) {
                calls.append(jsonCall)
            }
        }
        return calls
    }

    // MARK: - Anthropic <invoke name><parameter>

    /// - Input: `text` — ответ модели.
    /// - Output: вызовы из `<invoke>`-блоков.
    /// - What: регуляркой ловит имя и тело invoke, разбирает параметры.
    /// - Dependencies: `NSRegularExpression`, `WebToolCall`.
    package static func parseAnthropicInvokeCalls(from text: String) -> [WebToolCall] {
        guard let regex = try? NSRegularExpression(
            pattern: "<(?:antml:)?invoke\\s+([^>]*)>(.*?)</(?:antml:)?invoke>",
            options: [.dotMatchesLineSeparators]) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let openTag = scanner.substring(with: match.range(at: 1))
            let body = scanner.substring(with: match.range(at: 2))
            guard let rawName = attributeValue(named: "name", in: openTag),
                  let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else {
                continue
            }
            calls.append(WebToolCall(name: canonical, arguments: parseChildParameterBodies(in: body, strictPath: ListDirectoryPathArguments.isListDirectory(canonical))))
        }
        return calls
    }

    // MARK: - Anthropic <tool_use name><input>

    /// - Input: `text`.
    /// - Output: вызовы из `<tool_use>`-блоков.
    /// - What: регуляркой ловит имя и тело tool_use, разбирает параметры.
    /// - Dependencies: `NSRegularExpression`, `WebToolCall`.
    package static func parseToolUseCalls(from text: String) -> [WebToolCall] {
        guard let regex = try? NSRegularExpression(
            pattern: "<tool_use\\s+([^>]*)>(.*?)</tool_use>",
            options: [.dotMatchesLineSeparators]) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let openTag = scanner.substring(with: match.range(at: 1))
            let body = scanner.substring(with: match.range(at: 2))
            guard let rawName = attributeValue(named: "name", in: openTag),
                  let canonical = WebToolProtocolEmulator.canonicalToolName(rawName),
                  let inputBody = inputElementBody(in: body) else {
                continue
            }
            calls.append(WebToolCall(name: canonical, arguments: decodeInputBody(inputBody, toolName: canonical)))
        }
        return calls
    }

    // MARK: - <function_call name="…" arguments="{json}"> / <param>

    /// - Input: `text`.
    /// - Output: вызовы из `<function_call>`-блоков.
    /// - What: регуляркой ловит имя и тело function_call, разбирает параметры.
    /// - Dependencies: `NSRegularExpression`, `WebToolCall`.
    package static func parseFunctionCallTagCalls(from text: String) -> [WebToolCall] {
        guard let regex = try? NSRegularExpression(
            pattern: "<function_call\\s+([^>]*)>(.*?)</function_call>",
            options: [.dotMatchesLineSeparators]) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let openTag = scanner.substring(with: match.range(at: 1))
            let body = scanner.substring(with: match.range(at: 2))
            guard let rawName = attributeValue(named: "name", in: openTag),
                  let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else {
                continue
            }
            var arguments: [String: String] = [:]
            // Аргументы могут быть атрибутом: args="{json}" / arguments="{json}".
            if let jsonString = attributeValue(named: "arguments", in: openTag)
                ?? attributeValue(named: "args", in: openTag) {
                arguments = decodeJSONObjectString(jsonString, toolName: canonical)
            }
            if arguments.isEmpty {
                arguments = parseChildParameterBodies(in: body, strictPath: ListDirectoryPathArguments.isListDirectory(canonical))
            }
            calls.append(WebToolCall(name: canonical, arguments: arguments))
        }
        return calls
    }

    // MARK: - Общие помощники

    /// Вложенные `<param name="k">v</param>` / `<parameter name="k">v</parameter>`.
    /// - Input: `body` — String
    /// - Output: [String: String]
    /// - What: Вложенные `<param name="k">v</param>` / `<parameter name="k">v</parameter>`.
    /// - Dependencies: `NSRegularExpression`, `DSMLToolCallParser.decodeHTMLEntities`
    private static func parseChildParameterBodies(in body: String, strictPath: Bool) -> [String: String] {
        guard let regex = try? NSRegularExpression(
            pattern: "<(?:antml:)?(?:param|parameter)\\s+([^>]*)>([\\s\\S]*?)</(?:antml:)?(?:param|parameter)\\s*>",
            options: [.dotMatchesLineSeparators]) else { return [:] }
        let scanner = body as NSString
        var args: [String: String] = [:]
        for match in regex.matches(in: body, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let openTag = scanner.substring(with: match.range(at: 1))
            let value = scanner.substring(with: match.range(at: 2))
            guard let key = attributeValue(named: "name", in: openTag) else { continue }
            ListDirectoryPathArguments.record(DSMLToolCallParser.decodeHTMLEntities(value),
                                              for: key, in: &args, strictPath: strictPath)
        }
        return args
    }

    /// Тело `<input>…</input>` (без тегов).
    /// - Input: `body` — String
    /// - Output: String?
    /// - What: Тело `<input>…</input>` (без тегов).
    /// - Dependencies: `NSRegularExpression`
    private static func inputElementBody(in body: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "<input>([\\s\\S]*?)</input>",
            options: [.dotMatchesLineSeparators]) else { return nil }
        let scanner = body as NSString
        guard let match = regex.firstMatch(in: body, range: NSRange(location: 0, length: scanner.length)),
              match.numberOfRanges >= 2 else { return nil }
        return scanner.substring(with: match.range(at: 1))
    }

    /// `<input>` может быть JSON-объектом аргументов либо `key=value` парами.
    /// - Input: `input` — String
    /// - Output: [String: String]
    /// - What: `<input>` может быть JSON-объектом аргументов либо `key=value` парами.
    /// - Dependencies: `JSONSerialization.jsonObject`, `NSNumber`, `CFGetTypeID`, `CFBooleanGetTypeID`, `NSRegularExpression`, `Za`
    private static func decodeInputBody(_ input: String, toolName: String) -> [String: String] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            let json = decodeJSONObjectString(trimmed, toolName: toolName)
            if ListDirectoryPathArguments.isListDirectory(toolName) || !json.isEmpty { return json }
        }
        let strictPath = ListDirectoryPathArguments.isListDirectory(toolName)
        let values = parseKVPairs(trimmed, preserveEmptyValues: strictPath)
        if strictPath, values.isEmpty, !trimmed.isEmpty, trimmed != "{}" {
            return [ListDirectoryPathArguments.invalidMarker: "1"]
        }
        return values
    }

    /// Распарсить JSON-объект `{"k": "v", ...}` в [String: String].
    /// - Input: `json` — String
    /// - Output: [String: String]
    /// - What: Распарсить JSON-объект `{"k": "v", ...}` в [String: String].
    /// - Dependencies: `ToolArgumentJSON.strings(fromJSON:)`
    package static func decodeJSONObjectString(_ json: String, toolName: String? = nil) -> [String: String] {
        ToolArgumentJSON.strings(fromJSON: json, toolName: toolName) ?? [:]
    }

    /// `key=value` пары (значения могут быть в кавычках).
    /// - Input: `text` — String
    /// - Output: [String: String]
    /// - What: `key=value` пары (значения могут быть в кавычках).
    /// - Dependencies: `NSRegularExpression`, `Za`, `NSNotFound`
    package static func parseKVPairs(_ text: String, preserveEmptyValues: Bool = false) -> [String: String] {
        if preserveEmptyValues { return ListDirectoryPathArguments.strictPairs(text) }
        guard let regex = try? NSRegularExpression(
            pattern: "([A-Za-z_][A-Za-z0-9_.-]*)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|(\\S+))") else {
            return [:]
        }
        let scanner = text as NSString
        var args: [String: String] = [:]
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 6 {
            guard let key = match.range(at: 1).location != NSNotFound
                ? scanner.substring(with: match.range(at: 1))
                : nil else { continue }
            let value = substring(at: 3, in: match, of: scanner, allowEmpty: preserveEmptyValues)
                ?? substring(at: 4, in: match, of: scanner, allowEmpty: preserveEmptyValues)
                ?? substring(at: 5, in: match, of: scanner)
                ?? ""
            args[key] = value
        }
        return args
    }

    /// - Input: индекс группы, match, строка.
    /// - Output: подстрока группы или nil для отсутствующей/пустой.
    /// - What: безопасно извлекает группу регулярки.
    /// - Dependencies: `NSTextCheckingResult`.
    private static func substring(at index: Int, in match: NSTextCheckingResult,
                                  of scanner: NSString, allowEmpty: Bool = false) -> String? {
        let range = match.range(at: index)
        guard range.location != NSNotFound, allowEmpty || range.length > 0 else { return nil }
        return scanner.substring(with: range)
    }

    /// Значение атрибута `name="…"` из открывающего тега. Поддерживаются и
    /// двойные, и одинарные кавычки (`arguments='{"a": "b"}'`).
    /// - Input: `name` — String, `openTag` — String
    /// - Output: String?
    /// - What: Значение атрибута `name="…"` из открывающего тега. Поддерживаются и двойные, и одинарные кавычки (`arguments='{"a": "b"}'`).
    /// - Dependencies: `NSRegularExpression.escapedPattern`, `NSRegularExpression`, `NSNotFound`
    package static func attributeValue(named name: String, in openTag: String) -> String? {
        let pattern = "\(NSRegularExpression.escapedPattern(for: name))\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: openTag, range: NSRange(location: 0, length: (openTag as NSString).length)) else {
            return nil
        }
        let scanner = openTag as NSString
        if match.numberOfRanges >= 2, match.range(at: 1).location != NSNotFound {
            return scanner.substring(with: match.range(at: 1))
        }
        if match.numberOfRanges >= 3, match.range(at: 2).location != NSNotFound {
            return scanner.substring(with: match.range(at: 2))
        }
        return nil
    }

    // MARK: - <tool_name>NAME</tool_name>{json} (Qwen live 2026-12-11)

    /// - Input: текст ответа модели.
    /// - Output: вызовы, где имя — в `<tool_name>NAME</tool_name>`, а аргументы —
    ///   JSON-объект сразу за закрывающим тегом (только пробелы между ними).
    /// - What: локальный qwen печатает вызовы именно так обычным текстом, и
    ///   раньше они показывались сырым текстом вместо исполнения; оборванный
    ///   JSON вызова не даёт.
    /// - Dependencies: `decodeJSONObjectString`, `WebToolProtocolEmulator.canonicalToolName`.
    package static func parseToolNameJSONCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<tool_name>") || text.contains("⟨tool_name⟩") else { return [] }
        let pattern = "<tool_name>\\s*([A-Za-z_][A-Za-z0-9_.-]*)\\s*</tool_name>"
            + "|⟨tool_name⟩\\s*([A-Za-z_][A-Za-z0-9_.-]*)\\s*⟨/tool_name⟩"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        let fullRange = NSRange(location: 0, length: scanner.length)
        for match in regex.matches(in: text, range: fullRange) where match.numberOfRanges >= 3 {
            guard let rawName = substring(at: 1, in: match, of: scanner)
                    ?? substring(at: 2, in: match, of: scanner),
                  let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else {
                continue
            }
            let rest = scanner.substring(from: match.range(at: 0).location + match.range(at: 0).length)
            guard let json = immediateJSONObject(in: rest) else { continue }
            calls.append(WebToolCall(name: canonical, arguments: decodeJSONObjectString(json, toolName: canonical)))
        }
        return calls
    }

    /// - Input: текст сразу после `</tool_name>`.
    /// - Output: подстрока JSON-объекта, если первым не-пробельным символом
    ///   идёт `{` и скобки сбалансированы; иначе nil.
    /// - What: баланс считается с учётом строк и escape — фигурные скобки
    ///   внутри content не рвут объект, а обрезанный поток даёт nil.
    /// - Dependencies: нет.
    private static func immediateJSONObject(in text: String) -> String? {
        var index = text.startIndex
        while index < text.endIndex, text[index].isWhitespace {
            index = text.index(after: index)
        }
        guard index < text.endIndex, text[index] == "{" else { return nil }
        let start = index
        var depth = 0
        var inString = false
        var escaped = false
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return String(text[start...index]) }
            }
            index = text.index(after: index)
        }
        return nil
    }
}

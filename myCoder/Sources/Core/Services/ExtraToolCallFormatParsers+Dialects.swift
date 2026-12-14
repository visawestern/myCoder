import Foundation

/// Дополнительные диалекты вызовов инструментов (owner 2026-12-08: «добавь
/// все диалекты, какие сможешь»): Hermes, GLM/Qwen, Mistral/python_tag,
/// DeepSeek-спецтокены, атрибутная форма и Gemma. Вынесено из
/// ExtraToolCallFormatParsers.swift по лимиту размера файла; общие помощники
/// (decodeJSONObjectString/parseKVPairs/attributeValue) живут в основном файле.
extension ExtraToolCallFormatParsers {

    // MARK: - Hermes <name>/<args>

    /// Parses Hermes-style `<tool_call><name>…</name><args>{json}</args></tool_call>`
    /// blocks (and the bare `<name>…</name><args>…` form without the wrapper).
    ///
    /// - Input: `text` — raw model response.
    /// - Output: calls in document order; unknown tool names are skipped.
    /// - What: body is JSON, `<arg_key>` pairs, or `k=v` pairs.
    /// - Dependencies: `canonicalToolName`, `decodeJSONObjectString`, `parseKVPairs`.
    package static func parseHermesNameArgsCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<name") else { return [] }
        let pattern = "(?:<tool_call>\\s*)?<name\\s*>\\s*([A-Za-z_][A-Za-z0-9_.-]*)\\s*</name\\s*>\\s*<(?:args|arguments)>([\\s\\S]*?)</(?:args|arguments)>\\s*(?:</tool_call>)?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let rawName = scanner.substring(with: match.range(at: 1))
            guard let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else { continue }
            let body = scanner.substring(with: match.range(at: 2))
            calls.append(WebToolCall(name: canonical, arguments: decodeHermesArgsBody(body)))
        }
        return calls
    }

    /// Тело Hermes-аргументов: JSON-объект, пары `<arg_key>` или `k=v`.
    ///
    /// - Input: `body` — содержимое `<args>…</args>`.
    /// - Output: словарь аргументов (пустой при нечитаемом теле).
    /// - What: пробует JSON, затем tagged-пары, затем `k=v`.
    /// - Dependencies: `decodeJSONObjectString`, `parseKVPairs`.
    private static func decodeHermesArgsBody(_ body: String) -> [String: String] {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            let json = decodeJSONObjectString(trimmed)
            if !json.isEmpty { return json }
        }
        if trimmed.contains("<arg_key>") {
            return parseArgKeyPairs(in: trimmed)
        }
        return parseKVPairs(trimmed)
    }

    /// Пары `<arg_key>k</arg_key><arg_value>v</arg_value>`.
    ///
    /// - Input: `body` — текст с парами.
    /// - Output: словарь аргументов.
    /// - What: регулярный поиск пар с обрезкой ключей.
    /// - Dependencies: нет.
    private static func parseArgKeyPairs(in body: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(
            pattern: "<arg_key>([\\s\\S]*?)</arg_key>\\s*<arg_value>([\\s\\S]*?)</arg_value>") else { return [:] }
        let scanner = body as NSString
        var args: [String: String] = [:]
        for match in regex.matches(in: body, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let key = scanner.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                args[key] = scanner.substring(with: match.range(at: 2))
            }
        }
        return args
    }

    // MARK: - GLM/Qwen <function=><parameter=>

    /// Parses GLM/Qwen `<function=NAME><parameter=KEY>value</parameter>…</function>`
    /// (with or without the `<tool_call>` wrapper) and the bare-name variant
    /// `<tool_call>NAME<parameter=KEY>…</parameter></tool_call>`.
    ///
    /// - Input: `text` — raw model response.
    /// - Output: calls in document order; unknown tool names are skipped.
    /// - What: collects `<parameter=k>` bodies and trims pretty-print newlines.
    /// - Dependencies: `canonicalToolName`, `parseGLMParameters`.
    package static func parseGLMFunctionCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<function=") || text.contains("<parameter=") else { return [] }
        var calls: [WebToolCall] = []
        let scanner = text as NSString
        // Qwen3-Coder часто теряет `</function>` (сразу следующий
        // `<function=` или конец ответа) и `</parameter>` перед следующим
        // параметром. Блок заканчивается на закрывающем теге, на следующем
        // `<function=` или в конце текста; незакрытый блок принимается,
        // только если все его параметры закрыты (иначе это обрыв стрима и
        // исполнять обрезанный write_file нельзя).
        if let regex = try? NSRegularExpression(
            pattern: "<function=\\s*([A-Za-z_][A-Za-z0-9_.-]*)\\s*>([\\s\\S]*?)(</(?:function|tool_call)\\s*>|(?=<function=)|\\z)") {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
            where match.numberOfRanges >= 4 {
                let rawName = scanner.substring(with: match.range(at: 1))
                guard let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else { continue }
                let body = scanner.substring(with: match.range(at: 2))
                let closed = match.range(at: 3).length > 0
                guard closed || GLMParameterLogic.allParametersClosed(in: body) else { continue }
                calls.append(WebToolCall(name: canonical, arguments: parseGLMParameters(in: body, closed: closed)))
            }
        }
        if let regex = try? NSRegularExpression(
            pattern: "<tool_call>\\s*([A-Za-z_][A-Za-z0-9_.-]*)((?:\\s*<parameter=[\\s\\S]*?</parameter>)+)\\s*</tool_call>") {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
            where match.numberOfRanges >= 3 {
                let rawName = scanner.substring(with: match.range(at: 1))
                guard let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else { continue }
                let body = scanner.substring(with: match.range(at: 2))
                calls.append(WebToolCall(name: canonical, arguments: parseGLMParameters(in: body)))
            }
        }
        return calls
    }

    /// Пары `<parameter=KEY>value</parameter>`; значения обрезаются от
    /// пустот pretty-print по краям.
    ///
    /// - Input: `body` — текст с параметрами.
    /// - Output: словарь аргументов.
    /// - What: регулярный поиск параметров с обрезкой значений.
    /// - Dependencies: нет.
    private static func parseGLMParameters(in body: String, closed: Bool = true) -> [String: String] {
        // Значение без `</parameter>` заканчивается на следующем параметре;
        // последнее — на конце тела, только если сам блок был закрыт.
        let tail = closed ? "|\\z" : ""
        guard let regex = try? NSRegularExpression(
            pattern: "<parameter=\\s*([A-Za-z_][A-Za-z0-9_.-]*)\\s*>([\\s\\S]*?)(?:</parameter\\s*>|(?=<parameter=)\(tail))") else { return [:] }
        let scanner = body as NSString
        var args: [String: String] = [:]
        for match in regex.matches(in: body, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let key = scanner.substring(with: match.range(at: 1))
            let rawValue = scanner.substring(with: match.range(at: 2))
            let newlineTrimmed = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
            // Многострочное значение (код) сохраняет отступы; однострочное — триммится полностью.
            let value = newlineTrimmed.contains("\n")
                ? newlineTrimmed
                : newlineTrimmed.trimmingCharacters(in: .whitespaces)
            args[key] = value
        }
        return args
    }

    // MARK: - Marker JSON (Mistral [TOOL_CALLS], Hermes <|python_tag|>)

    /// Parses JSON calls introduced by `[TOOL_CALLS]` (Mistral) or
    /// `<|python_tag|>` (Hermes), and the Hunyuan A13B array block
    /// `<tool_calls>[{…}, …]</tool_calls>`: a single object or an array.
    ///
    /// - Input: `text` — raw model response.
    /// - Output: calls in document order; unknown tool names are skipped.
    /// - What: finds the balanced JSON value after each marker and decodes it.
    /// - Dependencies: `balancedJSONValue`, `decodeCallObject`.
    package static func parseMarkerJSONCalls(from text: String) -> [WebToolCall] {
        let markers = ["[TOOL_CALLS]", "<|python_tag|>", "<tool_calls>"]
        var indexed: [(offset: Int, call: WebToolCall)] = []
        for marker in markers {
            var searchStart = text.startIndex
            while let markerRange = text.range(of: marker, range: searchStart..<text.endIndex) {
                searchStart = markerRange.upperBound
                guard let open = text[markerRange.upperBound...].firstIndex(where: { $0 == "{" || $0 == "[" }),
                      let jsonText = balancedJSONValue(in: text, from: open),
                      let data = jsonText.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) else { continue }
                let offset = text.distance(from: text.startIndex, to: markerRange.lowerBound)
                if let dict = parsed as? [String: Any] {
                    if let call = decodeCallObject(dict) { indexed.append((offset, call)) }
                } else if let array = parsed as? [Any] {
                    for element in array {
                        if let dict = element as? [String: Any], let call = decodeCallObject(dict) {
                            indexed.append((offset, call))
                        }
                    }
                }
            }
        }
        return indexed.sorted { $0.offset < $1.offset }.map(\.call)
    }

    /// Сбалансированное JSON-значение (объект или массив) начиная с `start`.
    ///
    /// - Input: `text` и индекс открывающегося `{`/`[`.
    /// - Output: текст значения или `nil` при разбалансировке.
    /// - What: диапазон из `balancedJSONRange`.
    /// - Dependencies: `balancedJSONRange`.
    private static func balancedJSONValue(in text: String, from start: String.Index) -> String? {
        guard let range = balancedJSONRange(in: text, from: start) else { return nil }
        return String(text[range])
    }

    /// Диапазон сбалансированного JSON-значения (объект или массив).
    ///
    /// - Input: `text` и индекс открывающегося `{`/`[`.
    /// - Output: диапазон от открывающей до закрывающей скобки включительно;
    ///   `nil` при разбалансировке.
    /// - What: стек закрывающих скобок с учётом строк и экранирования;
    ///   общий сканер для парсеров и stripper'а (phi `functools[...]`).
    /// - Dependencies: нет.
    package static func balancedJSONRange(in text: String, from start: String.Index) -> Range<String.Index>? {
        var stack: [Character] = []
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
                switch ch {
                case "{": stack.append("}")
                case "[": stack.append("]")
                case "}", "]":
                    guard stack.last == ch else { return nil }
                    stack.removeLast()
                    if stack.isEmpty {
                        return start..<text.index(after: index)
                    }
                default: break
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// `{"name": …, "arguments": …}` → вызов (аргументы объектом или JSON-строкой).
    ///
    /// - Input: `dict` — распарсенный JSON-объект.
    /// - Output: вызов или `nil` для неизвестного инструмента.
    /// - What: канонизирует имя и приводит значения аргументов к строкам.
    /// - Dependencies: `canonicalToolName`, `decodeJSONObjectString`.
    private static func decodeCallObject(_ dict: [String: Any]) -> WebToolCall? {
        guard let rawName = dict["name"] as? String,
              let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else { return nil }
        var arguments: [String: String] = [:]
        let rawArgs = dict["arguments"] ?? dict["args"]
        if let argsDict = rawArgs as? [String: Any] {
            arguments = stringifyJSONValues(argsDict)
        } else if let argsString = rawArgs as? String {
            arguments = decodeJSONObjectString(argsString)
        }
        return WebToolCall(name: canonical, arguments: arguments)
    }

    /// Значения JSON-объекта → строки (булевы как `true`/`false`, вложенное — JSON).
    ///
    /// - Input: `dict` — словарь аргументов.
    /// - Output: `[String: String]`.
    /// - What: bool-совместимая строковая конверсия каждого значения.
    /// - Dependencies: нет.
    private static func stringifyJSONValues(_ dict: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in dict {
            if let s = value as? String {
                out[key] = s
            } else if let num = value as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                out[key] = num.boolValue ? "true" : "false"
            } else if JSONSerialization.isValidJSONObject(value),
                      let data = try? JSONSerialization.data(withJSONObject: value),
                      let json = String(data: data, encoding: .utf8),
                      value is [Any] || value is [String: Any] {
                out[key] = json
            } else {
                out[key] = "\(value)"
            }
        }
        return out
    }

    // MARK: - DeepSeek special tokens

    /// Parses DeepSeek `<｜tool▁call▁begin｜>function<｜tool▁sep｜>NAME` blocks
    /// followed by a fenced JSON body or a bare JSON object.
    ///
    /// - Input: `text` — raw model response.
    /// - Output: calls in document order; unknown tool names are skipped.
    /// - What: regex находит имя, сбалансированный JSON даёт аргументы.
    /// - Dependencies: `canonicalToolName`, `decodeJSONObjectString`, `balancedJSONValue`.
    package static func parseDeepSeekSpecialTokenCalls(from text: String) -> [WebToolCall] {
        guard text.contains("tool▁call▁begin") else { return [] }
        guard let regex = try? NSRegularExpression(
            pattern: "tool▁call▁begin｜>\\s*function<｜tool▁sep｜>\\s*([A-Za-z_][A-Za-z0-9_.-]*)") else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 2 {
            let rawName = scanner.substring(with: match.range(at: 1))
            guard let canonical = WebToolProtocolEmulator.canonicalToolName(rawName),
                  let nameRange = Range(match.range(at: 1), in: text) else { continue }
            // JSON только внутри этого вызова: не дальше 4000 символов и не за
            // границей следующего — иначе безаргументный вызов унаследует чужой JSON.
            let regionEnd = text.index(nameRange.upperBound, offsetBy: 4_000, limitedBy: text.endIndex) ?? text.endIndex
            let region = text[nameRange.upperBound..<regionEnd]
            let regionLimit = region.range(of: "tool▁call▁begin")?.lowerBound ?? region.endIndex
            guard let openBrace = region[..<regionLimit].firstIndex(of: "{"),
                  let jsonText = balancedJSONValue(in: text, from: openBrace) else { continue }
            calls.append(WebToolCall(name: canonical, arguments: decodeJSONObjectString(jsonText)))
        }
        return calls
    }

    // MARK: - Attribute <tool_call name="…">

    /// Parses `<tool_call name="…">body</tool_call>` (and the hyphenated
    /// `<tool-call>` spelling): body is JSON, `<arg_key>` pairs, or `k=v`.
    ///
    /// - Input: `text` — raw model response.
    /// - Output: calls in document order; unknown tool names are skipped.
    /// - What: имя из атрибута, аргументы из тела или атрибутов args/arguments.
    /// - Dependencies: `canonicalToolName`, `attributeValue`, `decodeHermesArgsBody`.
    package static func parseAttributeToolCallCalls(from text: String) -> [WebToolCall] {
        let lowered = text.lowercased()
        // Между `<tool_call` и атрибутом бывает пробел, таб или перенос
        // строки (pretty-printed ответы) — проверяем любой whitespace.
        guard lowered.range(of: "<tool[_-]call\\s", options: .regularExpression) != nil else {
            return []
        }
        guard let regex = try? NSRegularExpression(
            pattern: "<tool[_-]call\\s+([^>]*)>([\\s\\S]*?)</tool[_-]call\\s*>",
            options: [.caseInsensitive]) else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let openTag = scanner.substring(with: match.range(at: 1))
            let body = scanner.substring(with: match.range(at: 2))
            guard let rawName = attributeValue(named: "name", in: openTag),
                  let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else { continue }
            var arguments = decodeHermesArgsBody(body)
            if arguments.isEmpty,
               let jsonString = attributeValue(named: "arguments", in: openTag)
                ?? attributeValue(named: "args", in: openTag) {
                arguments = decodeJSONObjectString(jsonString)
            }
            calls.append(WebToolCall(name: canonical, arguments: arguments))
        }
        return calls
    }

    // MARK: - Gemma <start_function_call>

    /// Parses Gemma `<start_function_call>call:NAME{…}<end_function_call>` blocks.
    ///
    /// - Input: `text` — raw model response.
    /// - Output: calls in document order; unknown tool names are skipped.
    /// - What: маленький рекурсивный сканер пар ключ:значение (строки в `<|"|>…<|"|>`).
    /// - Dependencies: `canonicalToolName`, `parseGemmaObject`.
    package static func parseGemmaFunctionCalls(from text: String) -> [WebToolCall] {
        guard text.contains("<start_function_call>") else { return [] }
        guard let regex = try? NSRegularExpression(
            pattern: "<start_function_call>([\\s\\S]*?)<end_function_call>") else { return [] }
        let scanner = text as NSString
        var calls: [WebToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 2 {
            let body = scanner.substring(with: match.range(at: 1))
            let tokens = Array(body)
            var index = 0
            parseGemmaWhitespace(tokens, &index)
            if gemmaHasPrefix(tokens, index, "call:") {
                index += 5
            }
            let rawName = parseGemmaIdentifier(tokens, &index)
            guard let canonical = WebToolProtocolEmulator.canonicalToolName(rawName) else { continue }
            parseGemmaWhitespace(tokens, &index)
            guard index < tokens.count, tokens[index] == "{" else { continue }
            index += 1
            let arguments = parseGemmaObject(tokens, &index, depth: 0)
            calls.append(WebToolCall(name: canonical, arguments: arguments))
        }
        return calls
    }

    /// Пара ключ:значение Gemma-объекта до закрывающей `}`.
    ///
    /// - Input: `tokens` и текущий индекс сканера.
    /// - Output: словарь аргументов объекта.
    /// - What: цикл пар с вложенными значениями через `parseGemmaValue`.
    /// - Dependencies: `parseGemmaValue`, `parseGemmaIdentifier`.
    private static func parseGemmaObject(_ tokens: [Character], _ index: inout Int, depth: Int) -> [String: String] {
        var args: [String: String] = [:]
        while index < tokens.count {
            parseGemmaWhitespace(tokens, &index)
            guard index < tokens.count else { break }
            if tokens[index] == "}" {
                index += 1
                break
            }
            let key = parseGemmaIdentifier(tokens, &index)
            parseGemmaWhitespace(tokens, &index)
            guard index < tokens.count, tokens[index] == ":" else { break }
            index += 1
            let value = parseGemmaValue(tokens, &index, depth: depth + 1)
            if !key.isEmpty {
                args[key] = value
            }
            parseGemmaWhitespace(tokens, &index)
            if index < tokens.count, tokens[index] == "," {
                index += 1
            }
        }
        return args
    }

    /// Одно значение Gemma: строка `<|"|>`, объект, массив или голый токен.
    ///
    /// - Input: `tokens` и текущий индекс сканера.
    /// - Output: значение строкой (объекты/массивы — JSON-текстом).
    /// - What: диспетчеризация по первому значимому символу.
    /// - Dependencies: `parseGemmaObject`, `parseGemmaWhitespace`.
    private static func parseGemmaValue(_ tokens: [Character], _ index: inout Int, depth: Int) -> String {
        parseGemmaWhitespace(tokens, &index)
        guard index < tokens.count else { return "" }
        // Предел глубины: модельный текст контролирует вход, рекурсия по нему
        // обязана быть ограничена (иначе stack overflow на `[[[[…`).
        guard depth <= 16 else {
            index += 1
            return ""
        }
        if gemmaHasPrefix(tokens, index, "<|\"|>") {
            index += 5
            var value = ""
            while index < tokens.count, !gemmaHasPrefix(tokens, index, "<|\"|>") {
                value.append(tokens[index])
                index += 1
            }
            index += 5
            return value
        }
        if tokens[index] == "{" {
            index += 1
            let object = parseGemmaObject(tokens, &index, depth: depth + 1)
            return gemmaJSONString(object)
        }
        if tokens[index] == "[" {
            index += 1
            var elements: [String] = []
            while index < tokens.count {
                parseGemmaWhitespace(tokens, &index)
                guard index < tokens.count else { break }
                if tokens[index] == "]" {
                    index += 1
                    break
                }
                let before = index
                elements.append(parseGemmaValue(tokens, &index, depth: depth + 1))
                // Гарантия прогресса: значение на `}`/`]` не потребляется —
                // без этого шага массив `[}]` крутился бесконечно.
                if index == before { index += 1 }
                parseGemmaWhitespace(tokens, &index)
                if index < tokens.count, tokens[index] == "," {
                    index += 1
                }
            }
            return gemmaJSONString(elements)
        }
        var bare = ""
        while index < tokens.count, tokens[index] != ",", tokens[index] != "}", tokens[index] != "]" {
            bare.append(tokens[index])
            index += 1
        }
        return bare.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Идентификатор Gemma (буквы, цифры, `_`, `.`, `-`).
    ///
    /// - Input: `tokens` и текущий индекс сканера.
    /// - Output: прочитанный идентификатор.
    /// - What: жадное потребление допустимых символов.
    /// - Dependencies: нет.
    private static func parseGemmaIdentifier(_ tokens: [Character], _ index: inout Int) -> String {
        var name = ""
        while index < tokens.count {
            let ch = tokens[index]
            guard ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "-" else { break }
            name.append(ch)
            index += 1
        }
        return name
    }

    /// Пропуск пробелов в сканере Gemma.
    ///
    /// - Input: `tokens` и текущий индекс сканера.
    /// - Output: нет (индекс сдвинут).
    /// - What: consume whitespace-символов.
    /// - Dependencies: нет.
    private static func parseGemmaWhitespace(_ tokens: [Character], _ index: inout Int) {
        while index < tokens.count, tokens[index].isWhitespace {
            index += 1
        }
    }

    /// Проверка префикса в сканере Gemma по символам.
    ///
    /// - Input: `tokens`, `index`, `prefix`.
    /// - Output: `true`, если массив с индекса совпадает с префиксом.
    /// - What: посравнение посимвольно без аллокаций подстрок.
    /// - Dependencies: нет.
    private static func gemmaHasPrefix(_ tokens: [Character], _ index: Int, _ prefix: String) -> Bool {
        let chars = Array(prefix)
        guard index + chars.count <= tokens.count else { return false }
        return Array(tokens[index..<(index + chars.count)]) == chars
    }

    /// JSON-текст для вложенного значения Gemma.
    ///
    /// - Input: `value` — `[String: String]` или `[String]`.
    /// - Output: JSON-строка или пустой объект при невозможности.
    /// - What: `JSONSerialization` с фолбэком `"{}"`.
    /// - Dependencies: нет.
    private static func gemmaJSONString(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value),
              let json = String(data: data, encoding: .utf8) else { return "{}" }
        return json
    }

}

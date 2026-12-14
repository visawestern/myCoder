import Foundation

/// Удаление вызовов без закрывающего тега: общий `<tool_call>` (Hermes/XML/
/// attribute) и Hunyuan A13B `<tool_calls>[...]</tool_calls>`.
extension ToolProtocolStripping {

    /// Убирает незакрытый `<tool_call>`: удаляем тег и сразу следующий за ним
    /// вызов (JSON-объекты или `<arg_key>/<arg_value>`), не съедая прозу после.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без открытого тега и его полезной нагрузки.
    /// - What: находит открытые теги и для каждого снизу вверх удаляет тег
    ///   вместе с распознанным вызовом; нераспознанный хвост остаётся.
    /// - Dependencies: `toolCallPayloadEnd`.
    package static func removeUnclosedToolCallBlocks(_ text: String) -> String {
        guard text.contains("<tool_call") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "<tool_call\\b[^>]*>", options: [.caseInsensitive]) else { return text }
        let scanner = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        guard !matches.isEmpty else { return text }
        var out = text
        // С конца: удаление не сдвигает диапазоны ещё не обработанных тегов.
        for match in matches.reversed() {
            guard let tagRange = Range(match.range, in: out) else { continue }
            let payloadEnd = toolCallPayloadEnd(in: out, from: tagRange.upperBound)
            out.replaceSubrange(tagRange.lowerBound..<payloadEnd, with: "")
        }
        return out
    }

    /// Конец полезной нагрузки вызова после открытого `<tool_call>`.
    ///
    /// - Input: текст и позиция сразу за открывающим тегом.
    /// - Output: конец вызова (JSON-объекты или XML-пары) либо `start`.
    /// - What: сначала читает подряд идущие JSON-объекты с каноническими
    ///   именами; иначе — XML-вызов с `<arg_key>/<arg_value>`.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`,
    ///   `parseSingleCall`, `canonicalToolName`.
    private static func toolCallPayloadEnd(in text: String, from start: String.Index) -> String.Index {
        var index = start
        while index < text.endIndex, text[index].isWhitespace {
            index = text.index(after: index)
        }
        var end = start

        // Один или несколько JSON-вызовов подряд.
        while index < text.endIndex, text[index] == "{" {
            guard let (object, next) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: index),
                  let call = WebToolProtocolEmulator.parseSingleCall(object),
                  WebToolProtocolEmulator.canonicalToolName(call.name) != nil else { break }
            index = next
            end = next
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
        }
        if end > start { return end }

        // XML-вызов: имя инструмента и пары <arg_key>/<arg_value>.
        guard let argKey = text.range(of: "<arg_key>", range: index..<text.endIndex) else {
            return start
        }
        let name = text[index..<argKey.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty || WebToolProtocolEmulator.canonicalToolName(name) != nil else {
            return start
        }
        guard let close = text.range(of: "</arg_value>", options: .backwards,
                                     range: argKey.lowerBound..<text.endIndex) else {
            return start
        }
        return close.upperBound
    }

    /// Убирает Hunyuan A13B блок `<tool_calls>[ … ]</tool_calls>`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без обёртки и её JSON-массива; проза сохраняется.
    /// - What: парные блоки целиком, затем незакрытые (сбалансированный
    ///   массив с сохранением прозы после; оборванный поток — до конца
    ///   текста как недостроенный вызов), затем одиночные теги.
    /// - Dependencies: `removeUnclosedHunyuanToolCallsBlocks`.
    package static func removeHunyuanToolCallsBlocks(_ text: String) -> String {
        guard text.contains("<tool_calls") else { return text }
        var out = text
        if let regex = try? NSRegularExpression(
            pattern: "<tool_calls\\b[^>]*>[\\s\\S]*?</tool_calls\\s*>") {
            let range = NSRange(location: 0, length: (out as NSString).length)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "")
        }
        out = removeUnclosedHunyuanToolCallsBlocks(out)
        if let tags = try? NSRegularExpression(pattern: "</?tool_calls\\b[^>]*>") {
            let range = NSRange(location: 0, length: (out as NSString).length)
            out = tags.stringByReplacingMatches(in: out, range: range, withTemplate: "")
        }
        return out
    }

    /// Убирает незакрытый Hunyuan A13B блок `<tool_calls>[ … ]`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без открытого тега и его полезной нагрузки.
    /// - What: для каждого открытого тега берёт сбалансированное JSON-
    ///   значение; если массив оборван, удаляет остаток текста.
    /// - Dependencies: `balancedJSONValueEnd`.
    private static func removeUnclosedHunyuanToolCallsBlocks(_ text: String) -> String {
        guard text.contains("<tool_calls") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "<tool_calls\\b[^>]*>", options: [.caseInsensitive]) else { return text }
        let scanner = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: scanner.length))
        guard !matches.isEmpty else { return text }
        var out = text
        // С конца: удаление не сдвигает диапазоны ещё не обработанных тегов.
        for match in matches.reversed() {
            guard let tagRange = Range(match.range, in: out) else { continue }
            var payloadStart = tagRange.upperBound
            while payloadStart < out.endIndex, out[payloadStart].isWhitespace {
                payloadStart = out.index(after: payloadStart)
            }
            let end: String.Index
            if payloadStart < out.endIndex,
               out[payloadStart] == "[" || out[payloadStart] == "{",
               let balancedEnd = balancedJSONValueEnd(in: out, from: payloadStart) {
                end = balancedEnd
            } else {
                end = out.endIndex
            }
            out.replaceSubrange(tagRange.lowerBound..<end, with: "")
        }
        return out
    }

    /// Конец сбалансированного JSON-значения (объект или массив).
    ///
    /// - Input: текст и индекс открывающей скобки `{`/`[`.
    /// - Output: индекс сразу за закрывающей скобкой или `nil` при обрыве.
    /// - What: стек скобок с учётом строк и экранирования.
    /// - Dependencies: нет.
    private static func balancedJSONValueEnd(in text: String, from start: String.Index) -> String.Index? {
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
                        return text.index(after: index)
                    }
                default: break
                }
            }
            index = text.index(after: index)
        }
        return nil
    }
}

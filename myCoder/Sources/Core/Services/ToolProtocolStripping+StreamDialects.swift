import Foundation

/// Добивка stripper'а по матрице диалектов 2026-12-09: форматы, которые
/// парсеры уже ИСПОЛНЯЮТ, но которые оставались сырым текстом в пузыре.
/// Каждая функция парная к своему парсеру (`ExtraToolCallFormatParsers` /
/// `WebToolProtocolEmulator`): что распознано как вызов — не показывается.
extension ToolProtocolStripping {

    /// Phi: `functools[ {…}, … ]` — обёртка грамматики вокруг JSON-массива.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без `functools[...]`; проза вокруг сохраняется.
    /// - What: находит маркер, сбалансированный JSON-массив и удаляет всё от
    ///   маркера до закрывающей `]`; незакрытый (обрезанный стримом) массив
    ///   удаляется до конца текста — после него прозы уже нет.
    /// - Dependencies: `ExtraToolCallFormatParsers.balancedJSONRange`.
    package static func removePhiFunctoolsBlocks(_ text: String) -> String {
        guard text.contains("functools") else { return text }
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while let marker = text.range(of: "functools", range: searchStart..<text.endIndex) {
            searchStart = marker.upperBound
            var index = marker.upperBound
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex, text[index] == "[" else { continue }
            if let range = ExtraToolCallFormatParsers.balancedJSONRange(in: text, from: index) {
                ranges.append(marker.lowerBound..<range.upperBound)
                searchStart = range.upperBound
            } else {
                ranges.append(marker.lowerBound..<text.endIndex)
                break
            }
        }
        return removing(ranges, from: text)
    }

    /// Gemma: `<start_function_call>call:NAME{…}<end_function_call>`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без gemma-блоков; проза сохраняется.
    /// - What: парные блоки удаляются целиком, незакрытый (обрезанный
    ///   стримом) — до конца текста.
    /// - Dependencies: `removeBlocks`, `removeUnclosedBlocks`.
    package static func removeGemmaFunctionCalls(_ text: String) -> String {
        guard text.contains("<start_function_call>") else { return text }
        var out = removeBlocks(
            text,
            open: "<start_function_call\\s*>",
            close: "<end_function_call\\s*>")
        out = removeUnclosedBlocks(out, open: "<start_function_call\\s*>")
        return out
    }

    /// DeepSeek спецтокены: `<｜tool▁call▁begin｜>function<｜tool▁sep｜>NAME…`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без блоков и одиночных токенов; проза сохраняется.
    /// - What: парный блок begin…end удаляется целиком, незакрытый begin
    ///   (обрезанный стрим) режется до конца текста, оставшиеся одиночные
    ///   токены (`begin`/`end`/`sep`, ASCII `|` и `_` тоже) убираются.
    /// - Dependencies: `removeBlocks`, `removeUnclosedBlocks`,
    ///   `removeSelfClosingTags`.
    package static func removeDeepSeekToolTokens(_ text: String) -> String {
        let begin = "<[|｜]?tool[▁_]call[▁_]begin[|｜]?>"
        let end = "<[|｜]?tool[▁_]call[▁_]end[|｜]?>"
        guard text.contains("tool▁call") || text.contains("tool_call_begin") else {
            return text
        }
        var out = removeBlocks(text, open: begin, close: end)
        out = removeUnclosedBlocks(out, open: begin)
        out = removeSelfClosingTags(
            out,
            pattern: "<[|｜]?tool[▁_](?:call[▁_](?:begin|end)|sep)[|｜]?>")
        return out
    }

    /// Short-tagged XML из преамбулы: `<read_file>path=.</read_file>`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без пар `<известный инструмент>…</тот же>`.
    /// - What: тот же критерий, что у `parseShortTaggedCalls`: имя тега
    ///   канонизируется в инструмент; произвольный HTML не трогается.
    /// - Dependencies: `WebToolProtocolEmulator.canonicalToolName`.
    package static func removeShortTaggedToolCalls(_ text: String) -> String {
        guard text.contains("<"), text.contains(">") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "<([A-Za-z_][A-Za-z0-9_.-]*)>([^<>]*)</\\1>",
            options: [.dotMatchesLineSeparators]) else { return text }
        let scanner = text as NSString
        var ranges: [Range<String.Index>] = []
        for match in regex.matches(
            in: text,
            range: NSRange(location: 0, length: scanner.length)
        ) where match.numberOfRanges >= 3 {
            let name = scanner.substring(with: match.range(at: 1))
            guard WebToolProtocolEmulator.canonicalToolName(name) != nil,
                  let range = Range(match.range, in: text) else { continue }
            ranges.append(range)
        }
        return removing(ranges, from: text)
    }

    /// Informal-форма: `[tool call: NAME key "value" …]`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без таких вызовов; проза сохраняется.
    /// - What: тот же критерий, что у `parseInformalCalls`: первый токен
    ///   канонизируется в инструмент.
    /// - Dependencies: `WebToolProtocolEmulator.canonicalToolName`.
    package static func removeInformalToolCalls(_ text: String) -> String {
        guard text.contains("[tool call:") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "\\[tool call:\\s*([^\\]]+)\\]") else { return text }
        let scanner = text as NSString
        var ranges: [Range<String.Index>] = []
        for match in regex.matches(
            in: text,
            range: NSRange(location: 0, length: scanner.length)
        ) where match.numberOfRanges >= 2 {
            let body = scanner.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawName = body.split(separator: " ", maxSplits: 1).first.map(String.init),
                  WebToolProtocolEmulator.canonicalToolName(rawName) != nil,
                  let range = Range(match.range, in: text) else { continue }
            ranges.append(range)
        }
        return removing(ranges, from: text)
    }

    /// JSON после маркеров `[TOOL_CALLS]` (Mistral) и `<|python_tag|>` (Hermes).
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без маркера и его JSON-полезной нагрузки.
    /// - What: от каждого маркера берётся сбалансированное JSON-значение
    ///   (объект или массив) и удаляется вместе с маркером; незакрытый
    ///   (обрезанный стримом) хвост удаляется до конца текста.
    /// - Dependencies: `ExtraToolCallFormatParsers.balancedJSONRange`.
    package static func removeMarkerJSONBlocks(_ text: String) -> String {
        let markers = ["[TOOL_CALLS]", "<|python_tag|>"]
        var ranges: [Range<String.Index>] = []
        for marker in markers {
            var searchStart = text.startIndex
            while let markerRange = text.range(of: marker, range: searchStart..<text.endIndex) {
                searchStart = markerRange.upperBound
                guard let open = text[markerRange.upperBound...]
                    .firstIndex(where: { $0 == "{" || $0 == "[" }) else {
                    ranges.append(markerRange.lowerBound..<text.endIndex)
                    break
                }
                if let range = ExtraToolCallFormatParsers.balancedJSONRange(in: text, from: open) {
                    ranges.append(markerRange.lowerBound..<range.upperBound)
                    searchStart = range.upperBound
                } else {
                    ranges.append(markerRange.lowerBound..<text.endIndex)
                    break
                }
            }
        }
        return removing(ranges, from: text)
    }

    /// GLM/Qwen: `<function=NAME><parameter=k>v</parameter></function>`
    /// (обёртка `<tool_call>` необязательна).
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без блоков; проза сохраняется.
    /// - What: парные блоки удаляются, незакрытый (обрезанный стримом) —
    ///   до конца текста.
    /// - Dependencies: `removeBlocks`, `removeUnclosedBlocks`.
    package static func removeGLMFunctionBlocks(_ text: String) -> String {
        guard text.contains("<function=") else { return text }
        var out = removeBlocks(
            text,
            open: "<function=\\s*[^>]*>",
            close: "</(?:function|tool_call)\\s*>")
        out = removeUnclosedBlocks(out, open: "<function=\\s*[^>]*>")
        return out
    }

    /// Qwen-Agent: `✿FUNCTION✿: name ✿ARGS✿: {json}` и выдуманные моделью
    /// `✿RESULT✿`/`✿RETURN✿` до конца строки.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без этих блоков; проза сохраняется.
    /// - What: от маркера FUNCTION до конца сбалансированного JSON после
    ///   ARGS; незакрытый (обрезанный) — до конца текста.
    /// - Dependencies: `ExtraToolCallFormatParsers.balancedJSONRange`.
    package static func removeQwenAgentBlocks(_ text: String) -> String {
        guard text.contains("✿") else { return text }
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while let marker = text.range(of: "✿FUNCTION✿", range: searchStart..<text.endIndex) {
            guard let open = text[marker.upperBound...].firstIndex(of: "{"),
                  let json = ExtraToolCallFormatParsers.balancedJSONRange(in: text, from: open) else {
                ranges.append(marker.lowerBound..<text.endIndex)
                break
            }
            ranges.append(marker.lowerBound..<json.upperBound)
            searchStart = json.upperBound
        }
        var out = removing(ranges, from: text)
        out = removeSelfClosingTags(out, pattern: "✿(?:RESULT|RETURN)✿[^\\n]*")
        return out
    }

    /// Hermes name/args без обёртки: `<name>…</name><args>{…}</args>`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без таких пар; проза сохраняется.
    /// - What: удаляет связку name + args/arguments целиком (того же вызова).
    /// - Dependencies: `removeBlocks`.
    package static func removeHermesNameArgsBlocks(_ text: String) -> String {
        guard text.contains("<name"), text.contains("<args>") || text.contains("<arguments>") else {
            return text
        }
        return removeBlocks(
            text,
            open: "<name\\s*>",
            close: "</name\\s*>\\s*<(?:args|arguments)>[\\s\\S]*?</(?:args|arguments)>")
    }

    /// Убрать от ПЕРВОГО незакрытого открывающего токена до конца текста.
    ///
    /// - Input: текст и regex открывающего токена.
    /// - Output: текст без хвоста незакрытого блока.
    /// - What: первый оставшийся open-токен означает обрезанный стримом
    ///   вызов; всё после него — его полезная нагрузка, прозы там нет.
    /// - Dependencies: нет.
    package static func removeUnclosedBlocks(_ text: String, open: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: open) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let match = regex.firstMatch(in: text, range: range),
              let matchRange = Range(match.range, in: text) else { return text }
        return String(text[..<matchRange.lowerBound])
    }

    /// Удалить диапазоны справа налево (индексы не смещаются).
    ///
    /// - Input: исходный текст и диапазоны в его координатах.
    /// - Output: текст без этих диапазонов.
    /// - What: диапазоны сначала сливаются (пересечения бывают, когда
    ///   обрезанный хвост одного маркера включает следующий маркер), затем
    ///   удаляются в обратном порядке, чтобы ранние индексы остались
    ///   валидными.
    /// - Dependencies: нет.
    private static func removing(_ ranges: [Range<String.Index>],
                                 from text: String) -> String {
        guard !ranges.isEmpty else { return text }
        var merged: [Range<String.Index>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound < last.upperBound {
                merged[merged.count - 1] = last.lowerBound
                    ..< (last.upperBound < range.upperBound ? range.upperBound : last.upperBound)
            } else {
                merged.append(range)
            }
        }
        var out = text
        for range in merged.reversed() {
            out.removeSubrange(range)
        }
        return out
    }
}

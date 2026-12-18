import Foundation

/// Убирает из видимого текста сырые блоки протоколов вызова инструментов и
/// служебные статус-строки.
///
/// Живой дефект 2026-11-09: DSML-вызовы исполнялись (tool-call части с
/// результатами были), но сам `<｜DSML｜ calls>…</｜DSML｜ calls>` оставался в
/// `content` и показывался как ответ — вместе с «⏳ Running tools...».
/// Чистился только ```tool, поэтому DSML/Anthropic/function_call протекали
/// в пузырь. Вызовы должны жить в tool-call частях, а не в тексте.
package enum ToolProtocolStripping {

    /// Полный видимый текст: без блоков вызовов, без статус-строк, без
    /// лишних пустых строк. Служебные токены MiniMax вырезаются первым шагом.
    /// - Input: сырой текст ответа модели, в любом из поддерживаемых диалектов вызова.
    /// - Output: видимый текст: без блоков вызовов, статус-строк и лишних пустых строк;
    ///   пустая строка, если остались только fence-маркеры.
    /// - What: применяет чистильщики диалектов по порядку (порядок важен: имя+JSON
    ///   раньше босого JSON, salvage раньше баланса скобок).
    /// - Dependencies: `removeBlocks`, `removeSelfClosingTags`, `removeToolCallBlocks`,
    ///   `removeSpecialTokenBlocks`, чистильщики диалектов из соседних файлов,
    ///   `WebToolProtocolEmulator.strippingToolFences`, `stripStatusLines`.
    package static func visibleText(from text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = stripMiniMaxTokens(text)

        // DSML: сначала обёртка <calls> (внутри неё лежат invoke), затем
        // одиночные invoke без обёртки. Скобки бывают полнойширинными (｜).
        out = removeBlocks(out,
                           open: "<[|｜]?DSML[|｜]?\\s*calls\\s*>",
                           close: "</[|｜]?DSML[|｜]?\\s*calls\\s*>")
        out = removeBlocks(out,
                           open: "<[|｜]?DSML[|｜]?\\s*invoke\\s+[^>]*>",
                           close: "</[|｜]?DSML[|｜]?\\s*invoke\\s*>")

        // Anthropic-style блоки.
        out = removeBlocks(out, open: "<function_calls\\s*>", close: "</function_calls\\s*>")
        // Атрибутная форма `<tool_use name="…">`: open-паттерн обязан
        // допускать атрибуты, иначе вызов исполняется, а блок остаётся
        // в пузыре (матрица диалектов 2026-12-09).
        out = removeBlocks(out, open: "<tool_use\\b[^>]*>", close: "</tool_use\\s*>")
        out = removeBlocks(out, open: "<function_call\\b[^>]*>", close: "</function_call\\s*>")
        out = removeSelfClosingTags(out, pattern: "<function_call\\b[^>]*/>")

        // Cohere: ACTION-блоки целиком; теги каналов RESPONSE/TEXT — только
        // токены (текст внутри — настоящий ответ, его не вырезаем).
        out = removeBlocks(out,
                           open: "<\\|START_ACTION\\|>",
                           close: "<\\|END_ACTION\\|>")
        out = removeSelfClosingTags(out, pattern: "<\\|(START|END)_(ACTION|RESPONSE|TEXT|THINKING)\\|>")

        // MiniMax-обёртка целиком и одиночные теги обёртки без пары.
        out = removeBlocks(out, open: "<minimax:tool_call\\b[^>]*>", close: "</minimax:tool_call\\s*>")
        out = removeSelfClosingTags(out, pattern: "</?minimax:tool_call\\b[^>]*>")

        // ERNIE-style <ernie:tool_call>…</ernie:tool_call> и одиночные <invoke>.
        out = removeBlocks(out, open: "<ernie:tool_call\\b[^>]*>", close: "</ernie:tool_call\\s*>")
        out = removeBlocks(out, open: "<invoke\\b[^>]*>", close: "</invoke\\s*>")

        // Общий формат <tool_call>…</tool_call>, включая незакрытый блок:
        // модель печатает вызов JSON-объектами, исполнение уже сложилось в
        // tool-call спойлеры, а сырой блок оставался в пузыре (owner
        // screenshot 2026-12-05). Один парсер на все инструменты — правило
        // не зависит от имени тула.
        out = removeToolCallBlocks(out)
        out = removeHunyuanToolCallsBlocks(out)

        // Kimi K2 секция спецтокенов целиком (begin…end), затем одиночные
        // токены, оставшиеся от обрезанной секции.
        out = removeBlocks(out,
                           open: "<\\|tool_calls_section_begin\\|>",
                           close: "<\\|tool_calls_section_end\\|>")
        out = removeBlocks(out,
                           open: "<\\|tool_call_begin\\|>",
                           close: "<\\|tool_call_end\\|>")
        out = removeSelfClosingTags(out, pattern: "<\\|tool_calls_section_(begin|end)\\|>")
        out = removeSelfClosingTags(out, pattern: "<\\|tool_call_(begin|end|argument_begin)\\|>")

        // Диалекты, исполняемые парсерами, но не вычищавшиеся из текста
        // (матрица диалектов 2026-12-09): phi `functools[...]`, gemma
        // `<start_function_call>`, DeepSeek спецтокены, short-tagged
        // `<read_file>k=v</read_file>` и informal `[tool call: …]`.
        out = removePhiFunctoolsBlocks(out)
        out = removeGemmaFunctionCalls(out)
        out = removeDeepSeekToolTokens(out)
        out = removeMarkerJSONBlocks(out)
        out = removeGLMFunctionBlocks(out)
        out = removeQwenAgentBlocks(out)
        out = removeHermesNameArgsBlocks(out)
        out = removeShortTaggedToolCalls(out)
        out = removeInformalToolCalls(out)

        // Спец-токены протокола вызова (owner report 2026-12-03):
        // inkling-класс моделей печатает вызов прямо в текст ответа —
        // `<|messagemodel|>browserfetch<|contentinvoketooljson|>{json}<|end_message|>`.
        // Такой блок дублирует tool-call спойлер и выглядит как мусор в чате.
        out = removeSpecialTokenBlocks(out)
        out = removeUnclosedToolFence(out)
        out = removeInlineToolCalls(out)
        // Вызовы вида `name="readfile" {args}` без внешней скобки объекта —
        // та же утечка другой формы (owner screenshot 2026-12-07).
        out = removeNamedBareToolCalls(out)
        // Босые JSON-вызовы без имени перед объектом — тот же класс утечки.
        // После `removeInlineToolCalls`: имя+JSON убирается парой, иначе
        // остаётся голое имя тула.
        // Pretty-JSON write-вызовы с неэкранированными кавычками в content:
        // баланс скобок их не берёт, salvage знает точные диапазоны — первым.
        out = removeSalvagedBareWriteCalls(out)
        out = removeBareJSONToolCalls(out)
        // Одиночный хвост аргументов отдельной частью (`{"limit": 30}`).
        out = removeLoneArgObjectFragments(out)
        out = removeEmptyFences(out)

        // ```tool fences — тем же правилом, что и раньше.
        out = WebToolProtocolEmulator.strippingToolFences(from: out)

        out = stripStatusLines(out)
        out = collapseBlankLines(out)
        // Одиночные fence-маркеры без содержимого (стрим резал fence на
        // части: ` ``` ` отдельной текстовой частью) рендерились пустыми
        // CODE-спойлерами «1 строк» (owner report 2026-12-06). Если после
        // чистки остались только маркеры и пробелы — текста нет.
        if isOnlyFenceMarkers(out) { return "" }
        return out
    }

    /// - Input: текст после основной чистки.
    /// - Output: true, если ни одной содержательной строки нет — только
    ///   fence-маркеры (` ``` `, ` ```swift `), одинокие закрывающие
    ///   скобки (`}`, `)`, `]`) и пробелы.
    /// - What: защита от пустых CODE-блоков из порезанных стримом fence
    ///   и от одинокой `}` битого вызова отдельной частью (live
    ///   2026-12-06: отрисовывалась пустым CODE-спойлером); настоящий код
    ///   с содержимым сюда не попадает — у него есть строки с буквами.
    /// - Dependencies: нет.
    package static func isOnlyFenceMarkers(_ text: String) -> Bool {
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.allSatisfy({ $0 == "}" || $0 == ")" || $0 == "]" }) { continue }
            guard trimmed.hasPrefix("```") else { return false }
            let rest = trimmed.dropFirst(3)
            guard rest.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "+" || $0 == "-" || $0 == "." }) else { return false }
        }
        return true
    }

    /// - Input: текст после удаления вызовов.
    /// - Output: текст без пустых fence-блоков (только язык/пробелы между ```).
    /// - What: пустой спойлер CODE оставался после вырезания JSON-вызова
    ///   из fence (директива владельца 2026-12-05); настоящие блоки кода
    ///   с содержимым не трогаются.
    /// - Dependencies: нет.
    package static func removeEmptyFences(_ text: String) -> String {
        guard text.contains("```") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "```[^\\n`]*\\n\\s*```", options: []) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let stripped = regex.stringByReplacingMatches(
            in: text, range: range, withTemplate: "")
        return collapseBlankLines(stripped)
    }

    /// Есть ли в тексте хоть один блок вызова инструмента.
    /// - Input: текст ответа модели.
    /// - Output: true, если чистка что-то убрала бы, кроме пустых строк.
    /// - What: сравнивает `visibleText` с исходником после схлопывания пустых строк.
    /// - Dependencies: `visibleText(from:)`, `collapseBlankLines`.
    package static func containsToolProtocol(_ text: String) -> Bool {
        visibleText(from: text) != collapseBlankLines(text)
    }

    // MARK: - Blocks

    /// - Input: текст и регулярные выражения открывающего и закрывающего тегов.
    /// - Output: текст без парных блоков (нежадно, от открытия до ближайшего закрытия);
    ///   при неверном шаблоне — исходный текст.
    /// - What: вырезает каждую пару вместе с содержимым.
    /// - Dependencies: `NSRegularExpression`.
    package static func removeBlocks(_ text: String, open: String, close: String) -> String {
        let pattern = "\(open)[\\s\\S]*?\(close)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    /// - Input: текст и регулярное выражение одиночного тега.
    /// - Output: текст без совпадений; при неверном шаблоне — исходный текст.
    /// - What: убирает только сами теги, содержимое между ними не трогает.
    /// - Dependencies: `NSRegularExpression`.
    package static func removeSelfClosingTags(_ text: String, pattern: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    // MARK: - Inline tool calls without tokens

    /// Голый вызов инструмента в тексте: `listdir{"name": "listdir", ...}`.
    ///
    /// Некоторые модели печатают вызов без спец-токенов и без fence —
    /// просто `имя{json}`, иногда несколько подряд (owner report
    /// 2026-12-03). Такой текст дублирует tool-call спойлер и выглядит как
    /// мусор в ответе. Узнаём по паре «идентификатор + JSON с ключом
    /// "name"»: в проде такого не бывает, а скобки в обычном коде всегда
    /// отделены пробелом или именем функции с телом.
    private static let inlineToolCallPattern = #"(?<![A-Za-z0-9_"])([a-z][a-z0-9_]*)\{(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*"name"\s*:\s*"[^"]*"(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*\}"#

    /// Незакрытый ```` ```tool ```` fence: стрим оборвался посередине, и
    /// fence остался без закрывающей тройки. Такой блок `MarkdownCodeSegmentLogic`
    /// рисует как код («Tool» + сырой JSON) —owner report 2026-12-03.
    ///
    /// Закрытый fence сюда не попадает: ``` после содержимого означает,
    /// что дальше идёт обычный prose, и съедать его нельзя (регрессия
    /// 2026-12-03: ответ «```tool…```\nОтвет.» терял абзац «Ответ.»).
    private static let unclosedToolFencePattern = #"```tool\s*\n(?:(?!```)[\s\S])*$"#

    /// Есть ли незакрытый ```tool fence.
    /// - Input: текст ответа модели.
    /// - Output: true, если есть ```tool без закрывающей тройки.
    /// - What: проверка перед вырезанием, чтобы не гонять замену зря.
    /// - Dependencies: `firstMatch(of:in:)`, `unclosedToolFencePattern`.
    package static func containsUnclosedToolFence(_ text: String) -> Bool {
        firstMatch(of: unclosedToolFencePattern, in: text) != nil
    }

    /// Убрать незакрытый ```tool fence (до конца текста).
    /// - Input: текст ответа модели.
    /// - Output: текст без незакрытого ```tool fence и всего после него.
    /// - What: оборванный стримом fence иначе рисуется как код с сырым JSON.
    /// - Dependencies: `containsUnclosedToolFence`, `collapseBlankLines`.
    package static func removeUnclosedToolFence(_ text: String) -> String {
        guard containsUnclosedToolFence(text) else { return text }
        guard let regex = try? NSRegularExpression(pattern: unclosedToolFencePattern, options: []) else {
            return text
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return collapseBlankLines(
            regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        )
    }

    /// Есть ли в тексте голый вызов инструмента.
    /// - Input: текст ответа модели.
    /// - Output: true, если есть вызов вида `имя{json с "name"}`.
    /// - What: дешёвый отсев по `{` и `"` перед регулярным выражением.
    /// - Dependencies: `firstMatch(of:in:)`, `inlineToolCallPattern`.
    package static func containsInlineToolCall(_ text: String) -> Bool {
        guard text.contains("{"), text.contains("\"") else { return false }
        return firstMatch(of: inlineToolCallPattern, in: text) != nil
    }

    /// Убрать голые вызовы, сохранив prose вокруг них.
    /// - Input: текст ответа модели.
    /// - Output: текст без голых вызовов `имя{json}`, проза вокруг сохраняется.
    /// - What: вырезает все совпадения и схлопывает пустые строки.
    /// - Dependencies: `containsInlineToolCall`, `collapseBlankLines`.
    package static func removeInlineToolCalls(_ text: String) -> String {
        guard containsInlineToolCall(text) else { return text }
        guard let regex = try? NSRegularExpression(pattern: inlineToolCallPattern, options: []) else {
            return text
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let stripped = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return collapseBlankLines(stripped)
    }

    // MARK: - Special-token protocol blocks

    /// Спец-токены протокола вызова. Число труб у модели плавающее
    /// (`<|messagemodel|>`, `<|messagemodel||>`, `<|message_model|>`), поэтому
    /// матчим по имени и допускаем любые `|` перед закрывающей скобкой.
    private static let tokenNames = [
        "messagemodel", "message_model",
        "contentinvoketooljson", "content_invoke_tool_json",
        "invoketooljson", "invoke_tool_json",
        "end_message", "endmessage", "tooljson", "tool_json",
    ]
    private static var tokenPattern: String {
        "<\\|(?:" + tokenNames.joined(separator: "|") + ")\\|+>"
    }

    /// - Input: регулярное выражение и текст.
    /// - Output: первое совпадение или nil (также при неверном шаблоне).
    /// - What: общая обёртка над `NSRegularExpression.firstMatch`.
    /// - Dependencies: `NSRegularExpression`.
    private static func firstMatch(of pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, options: [], range: range)
    }

    /// Есть ли в тексте спец-токены протокола вызова.
    /// - Input: текст ответа модели.
    /// - Output: true, если есть спец-токен протокола (`<|messagemodel|>` и родня).
    /// - What: отсев по `<|` перед регулярным выражением.
    /// - Dependencies: `firstMatch(of:in:)`, `tokenPattern`.
    package static func containsSpecialTokenProtocol(_ text: String) -> Bool {
        guard text.contains("<|") else { return false }
        return firstMatch(of: tokenPattern, in: text) != nil
    }

    /// Целиком убирает блок `<|messagemodel…|> … <|…|>` (включая JSON внутри),
    /// затем подтирает оставшиеся одиночные спец-токены. Незакрытый
    /// `<|messagemodel…|>` — оборванный стримом вызов: после него прозы нет.
    /// Проза вокруг токенов не трогается.
    /// - Input: текст ответа модели.
    /// - Output: текст без блоков `<|messagemodel…|>` и одиночных спец-токенов.
    /// - What: при терминаторе режет до последнего токена, без него — до конца
    ///   текста; затем подтирает одиночные токены.
    /// - Dependencies: `firstMatch(of:in:)`, `tokenPattern`, `NSRegularExpression`.
    package static func removeSpecialTokenBlocks(_ text: String) -> String {
        guard text.contains("<|") else { return text }
        var out = text
        let openToken = "<\\|messagemodel\\|+>"
        // Блок без токена-терминатора: вызов обрезан стримом, и после
        // `messagemodel` прозы нет — всё остальное полезная нагрузка вызова
        // (имя + JSON). Убираем до конца текста, иначе JSON вызова остаётся
        // в пузыре (owner report 2026-12-03: `…<|contentinvoketooljson|>
        // {"url": …}` без `<|end_message|>`).
        let hasTerminator = firstMatch(
            of: "<\\|(?:end_message|endmessage)\\|+>", in: text) != nil
        let blockPattern = hasTerminator
            // Полный блок: от messagemodel до следующего спец-токена.
            // Жадный захват: вызов может содержать несколько токенов
            // (имя + JSON + терминатор), и обрывать нужно на ПОСЛЕДНЕМ,
            // иначе JSON остаётся в пузыре.
            ? "\(openToken)[\\s\\S]*(?:\(tokenPattern))"
            // Незакрытый блок: messagemodel без терминатора до конца текста.
            : "\(openToken)[\\s\\S]*$"
        if let regex = try? NSRegularExpression(pattern: blockPattern, options: []) {
            let range = NSRange(location: 0, length: (out as NSString).length)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "")
        }
        // Незакрытый блок: messagemodel без пары до конца текста.
        if let regex = try? NSRegularExpression(
            pattern: "\(openToken)[\\s\\S]*$",
            options: []
        ) {
            let range = NSRange(location: 0, length: (out as NSString).length)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "")
        }
        // Одинокие токены: проза остаётся, токены уходят.
        if let regex = try? NSRegularExpression(pattern: tokenPattern, options: []) {
            let range = NSRange(location: 0, length: (out as NSString).length)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "")
        }
        return out
    }

    // MARK: - Status lines

    /// Служебные строки, которые не являются ответом модели: «⏳ Running
    /// tools...», «Waiting for X to respond…», «Thinking… (model)»,
    /// «Sent via …». Убираем строку целиком, а не только маркер.
    /// - Input: текст ответа.
    /// - Output: текст без служебных строк статуса.
    /// - What: строка удаляется целиком, пустые строки остаются.
    /// - Dependencies: нет.
    private static func stripStatusLines(_ text: String) -> String {
        let kept = text.components(separatedBy: "\n").filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return true }
            if trimmed.contains("⏳") || trimmed.contains("Running tools") { return false }
            if trimmed.hasPrefix("Waiting for "), trimmed.contains("to respond") { return false }
            if trimmed.hasPrefix("Thinking… (") { return false }
            if trimmed.hasPrefix("Sent via ") { return false }
            return true
        }
        return kept.joined(separator: "\n")
    }

    /// - Input: текст.
    /// - Output: текст, где три и больше переводов строки сжаты до двух, без пробелов
    ///   по краям.
    /// - What: финальная нормализация после вырезаний.
    /// - Dependencies: нет.
    package static func collapseBlankLines(_ text: String) -> String {
        text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

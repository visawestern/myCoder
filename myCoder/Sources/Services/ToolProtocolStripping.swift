import Foundation

/// Убирает из видимого текста сырые блоки протоколов вызова инструментов и
/// служебные статус-строки.
///
/// Живой дефект 2026-11-09: DSML-вызовы исполнялись (tool-call части с
/// результатами были), но сам `<｜DSML｜ calls>…</｜DSML｜ calls>` оставался в
/// `content` и показывался как ответ — вместе с «⏳ Running tools...».
/// Чистился только ```tool, поэтому DSML/Anthropic/function_call протекали
/// в пузырь. Вызовы должны жить в tool-call частях, а не в тексте.
enum ToolProtocolStripping {

    /// Полный видимый текст: без блоков вызовов, без статус-строк, без
    /// лишних пустых строк. Служебные токены MiniMax вырезаются первым шагом.
    static func visibleText(from text: String) -> String {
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
        out = removeBlocks(out, open: "<tool_use\\s*>", close: "</tool_use\\s*>")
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
        // Hunyuan A13B: <tool_calls>[{…}, …]</tool_calls> — массив вызовов,
        // включая незакрытый блок и обрезанный поток (см. helper ниже).
        out = removeBlocks(out, open: "<tool_calls\\b[^>]*>", close: "</tool_calls\\s*>")
        out = removeUnclosedHunyuanToolCallsBlocks(out)
        out = removeSelfClosingTags(out, pattern: "</?tool_calls\\b[^>]*>")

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
    static func isOnlyFenceMarkers(_ text: String) -> Bool {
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
    static func removeEmptyFences(_ text: String) -> String {
        guard text.contains("```") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "```[^\\n`]*\\n\\s*```", options: []) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let stripped = regex.stringByReplacingMatches(
            in: text, range: range, withTemplate: "")
        return collapseBlankLines(stripped)
    }

    /// Есть ли в тексте хоть один блок вызова инструмента.
    static func containsToolProtocol(_ text: String) -> Bool {
        visibleText(from: text) != collapseBlankLines(text)
    }

    // MARK: - Blocks

    private static func removeBlocks(_ text: String, open: String, close: String) -> String {
        let pattern = "\(open)[\\s\\S]*?\(close)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private static func removeSelfClosingTags(_ text: String, pattern: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    // MARK: - Inline tool calls without tokens

    // MARK: - <tool_call> wrapper and bare JSON calls

    /// Убирает `<tool_call>…</tool_call>` и незакрытые блоки этого формата.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без обёрток и их JSON/XML-полезной нагрузки; проза
    ///   вокруг сохраняется.
    /// - What: сначала парные блоки, затем оставшиеся открытые теги вместе с
    ///   идущими сразу за ними вызовами. Закрывающий тег модели часто теряют
    ///   (owner screenshot 2026-12-05), поэтому незакрытый вариант — не
    ///   исключение, а штатная ветка.
    static func removeToolCallBlocks(_ text: String) -> String {
        guard text.contains("<tool_call") else { return text }
        var out = removeBlocks(text, open: "<tool_call\\b[^>]*>", close: "</tool_call\\s*>")
        out = removeUnclosedToolCallBlocks(out)
        return out
    }

    /// Незакрытый `<tool_call>`: удаляем тег и сразу следующий за ним вызов
    /// (JSON-объекты или `<arg_key>/<arg_value>`), не съедая прозу после.
    private static func removeUnclosedToolCallBlocks(_ text: String) -> String {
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
    private static func toolCallPayloadEnd(in text: String, from start: String.Index) -> String.Index {
        var index = start
        func skipWhitespace() {
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
        }
        skipWhitespace()
        var end = start

        // Один или несколько JSON-вызовов подряд.
        while index < text.endIndex, text[index] == "{" {
            guard let (object, next) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: index),
                  let call = WebToolProtocolEmulator.parseSingleCall(object),
                  WebToolProtocolEmulator.canonicalToolName(call.name) != nil else { break }
            index = next
            end = next
            skipWhitespace()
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

    /// Убирает незакрытый Hunyuan A13B блок `<tool_calls>[ … ]`.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без открытого тега и его полезной нагрузки; проза
    ///   после завершённого массива сохраняется.
    /// - What: для каждого открытого тега берёт сбалансированное JSON-
    ///   значение; если массив оборван (поток/генерация), удаляет остаток
    ///   текста — это недостроенный вызов, а не проза.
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

    /// Вызовы вида `name="readfile" {"path": …}` — имя с кавычками и пробелом,
    /// затем голый объект аргументов без внешней скобки (owner screenshot
    /// 2026-12-07: `name="readfile" {"path": "docs/POCROADMAP.md", …}`).
    /// Исполнение их уже понимает, в тексте это дубль спойлера.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без таких вызовов; проза вокруг сохраняется.
    /// - What: находит `name=` с границей слова, каноническое имя тула в
    ///   кавычках и следующий за ним сбалансированный объект; без объекта
    ///   или с неканоническим именем текст не трогается.
    /// - Dependencies: `WebToolProtocolEmulator.canonicalToolName`,
    ///   `WebToolProtocolEmulator.balancedJSONObject`.
    static func removeNamedBareToolCalls(_ text: String) -> String {
        guard text.contains("name=") else { return text }
        let ns = text as NSString
        var ranges: [Range<String.Index>] = []
        var searchFrom = 0
        while searchFrom < ns.length {
            let found = ns.range(
                of: "name=", options: [],
                range: NSRange(location: searchFrom, length: ns.length - searchFrom))
            guard found.location != NSNotFound else { break }
            searchFrom = found.location + found.length
            if found.location > 0,
               let prev = UnicodeScalar(ns.character(at: found.location - 1)),
               Character(prev).isLetter || Character(prev).isNumber || prev == "_" {
                continue
            }
            var i = found.location + found.length
            while i < ns.length, ns.character(at: i) == 32 || ns.character(at: i) == 9 { i += 1 }
            guard i < ns.length, ns.character(at: i) == 34 else { continue }
            var j = i + 1
            while j < ns.length, ns.character(at: j) != 34 { j += 1 }
            guard j < ns.length else { continue }
            let name = ns.substring(with: NSRange(location: i + 1, length: j - i - 1))
            guard WebToolProtocolEmulator.canonicalToolName(name) != nil else { continue }
            var k = j + 1
            while k < ns.length, ns.character(at: k) == 32 || ns.character(at: k) == 9 { k += 1 }
            guard k < ns.length, ns.character(at: k) == 123,
                  let objectStart = Range(NSRange(location: k, length: 1), in: text),
                  let (_, next) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: objectStart.lowerBound),
                  let nameStart = Range(found, in: text) else { continue }
            ranges.append(nameStart.lowerBound..<next)
        }
        guard !ranges.isEmpty else { return text }
        var out = text
        for range in ranges.reversed() {
            out.removeSubrange(range)
        }
        return collapseBlankLines(out)
    }

    /// Ключи аргументов тулов: одиночный JSON-объект только с ними — хвост
    /// разорванного стримингом вызова (`{"limit": 30}` отдельной частью).
    private static let loneArgKeys: Set<String> = [
        "path", "offset", "limit", "command", "query", "pattern", "url",
        "branch", "message", "remote", "glob", "timeout", "staged",
        "create", "addAll", "content", "oldString", "newString",
    ]

    /// Одиночный объект из ключей аргументов на весь текст — фрагмент
    /// разорванного вызова; настоящий JSON в прозе с лишними ключами цел.
    ///
    /// - Input: текст (часть сообщения).
    /// - Output: пустая строка для фрагмента, иначе исходный текст.
    /// - What: весь текст — один сбалансированный объект, все ключи —
    ///   известные ключи аргументов тулов.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`.
    static func removeLoneArgObjectFragments(_ text: String) -> String {
        isLoneArgObject(text) ? "" : text
    }

    /// Весь текст — один JSON-объект только из ключей аргументов тулов.
    ///
    /// - Input: кандидатный фрагмент (часть сообщения или тело fence).
    /// - Output: true для хвоста разорванного вызова вида `{"limit": 30}`.
    /// - What: сбалансированный объект на весь текст; все ключи — известные
    ///   аргументы; настоящий JSON с прочими ключами не матчится.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`.
    static func isLoneArgObject(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return false }
        guard let (object, next) = WebToolProtocolEmulator.balancedJSONObject(
            in: trimmed, from: trimmed.startIndex), next == trimmed.endIndex else {
            return false
        }
        guard let data = object.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !dict.isEmpty else {
            return false
        }
        return dict.keys.allSatisfy({ loneArgKeys.contains($0) })
    }

    /// Босые JSON-объекты вызова без обёртки: `{"name": "list_dir", "args": …}`.
    ///
    /// Исполнение их уже понимает (`parseUnfencedJSONToolCalls`), поэтому в
    /// тексте ответа они — дубликат спойлера. Удаляем только объекты с
    /// известным именем инструмента и ключом аргументов, чтобы не задеть
    /// обычный JSON в прозе.
    static func removeBareJSONToolCalls(_ text: String) -> String {
        // Только "name": битый вызов со скриншота владельца (2026-12-07)
        // вообще без ключа "args" — ранний выход по args пропускал его в чат.
        guard text.contains("\"name\"") else {
            return text
        }
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "{" else {
                index = text.index(after: index)
                continue
            }
            guard let (object, next) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: index) else {
                // Незакрытый объект: провайдер теряет внешнюю скобку
                // (live 2026-12-06: fence с `{"name": …, "args": {…}` без
                // финального `}`), поэтому баланс не сходится и вызов
                // утекал в чат сырым JSON. Кандидат — до конца строки или
                // до закрывающего fence; `parseSingleCall` чинит
                // недостающие скобки сам (`repairedJSONObject`).
                var segmentEnd = text.endIndex
                if let fence = text.range(of: "\n```", range: index..<text.endIndex) {
                    segmentEnd = fence.lowerBound
                } else if let newline = text.range(of: "\n", range: index..<text.endIndex) {
                    segmentEnd = newline.lowerBound
                }
                let candidate = String(text[index..<segmentEnd])
                if let call = WebToolProtocolEmulator.parseSingleCall(candidate),
                   WebToolProtocolEmulator.canonicalToolName(call.name) != nil {
                    ranges.append(index..<segmentEnd)
                    index = segmentEnd
                    continue
                }
                if looksLikeToolCallObject(candidate) {
                    ranges.append(index..<callRangeEnd(in: text, from: segmentEnd))
                    index = segmentEnd
                    continue
                }
                index = text.index(after: index)
                continue
            }
            if object.contains("\"name\""),
               object.contains("\"args\"") || object.contains("\"arguments\"")
               || looksLikeToolCallObject(object) {
                let parsed = WebToolProtocolEmulator.parseSingleCall(object)
                    .flatMap { WebToolProtocolEmulator.canonicalToolName($0.name) != nil ? $0 : nil }
                if parsed != nil {
                    ranges.append(index..<next)
                } else if looksLikeToolCallObject(object) {
                    // Битый объект: после него часто висит одинокая
                    // закрывающая скобка внешней оболочки — сносим и её.
                    ranges.append(index..<callRangeEnd(in: text, from: next))
                }
            }
            index = next
        }
        guard !ranges.isEmpty else { return text }
        var out = text
        for range in ranges.reversed() {
            out.removeSubrange(range)
        }
        return out
    }

    /// Толерантное распознавание объекта-вызова, когда строгий JSON-парсер
    /// отказал (live 2026-12-06: `"args": "query": "…"` — провайдер теряет
    /// открывающую скобку аргументов, объект становится невалидным JSON,
    /// но вызов при этом исполняется и дублируется спойлером).
    ///
    /// - Input: `object` — кандидатный `{…}` фрагмент текста.
    /// - Output: true, если внутри есть `"name": "<канонический тул>"` и
    ///   ключ `"args"`/`"arguments"` — или битая форма без ключа args
    ///   (owner screenshot 2026-12-07): дубль `"name"` либо вложенный
    ///   объект аргументов сразу после первой пары имени
    ///   (`{"name": "readfile", {"limit": 60}, "name": …}`).
    /// - What: имя достаётся regex'ом по сырому тексту; обычный JSON в
    ///   прозе с неканоническим именем или с одним лишь именем не трогается.
    /// - Dependencies: `WebToolProtocolEmulator.canonicalToolName`.
    static func looksLikeToolCallObject(_ object: String) -> Bool {
        guard object.contains("\"name\""),
              let regex = try? NSRegularExpression(
                pattern: "\"name\"\\s*:\\s*\"([^\"]+)\"") else { return false }
        let range = NSRange(location: 0, length: (object as NSString).length)
        guard let match = regex.firstMatch(in: object, range: range),
              match.numberOfRanges >= 2,
              let nameRange = Range(match.range(at: 1), in: object),
              WebToolProtocolEmulator.canonicalToolName(String(object[nameRange])) != nil
        else { return false }
        if object.contains("\"args\"") || object.contains("\"arguments\"") {
            return true
        }
        let nameOccurrences = object.components(separatedBy: "\"name\"").count - 1
        if nameOccurrences >= 2 { return true }
        return object.contains("\", {") || object.contains("\",{")
    }

    /// Конец диапазона сноса битого вызова: перепрыгивает пробелы и
    /// поглощает одну одинокую закрывающую скобку на своей строке.
    ///
    /// - Input: `text` — исходник; `end` — конец объекта-кандидата.
    /// - Output: индекс после поглощённой `}` или исходный `end`.
    /// - What: скобка поглощается только если на её строке кроме неё
    ///   ничего нет — проза после вызова не трогается.
    /// - Dependencies: нет.
    static func callRangeEnd(in text: String, from end: String.Index) -> String.Index {
        var probe = end
        while probe < text.endIndex && text[probe].isWhitespace {
            probe = text.index(after: probe)
        }
        guard probe < text.endIndex && text[probe] == "}" else { return end }
        var rest = text.index(after: probe)
        while rest < text.endIndex && text[rest] != "\n" {
            guard text[rest].isWhitespace else { return end }
            rest = text.index(after: rest)
        }
        return text.index(after: probe)
    }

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
    static func containsUnclosedToolFence(_ text: String) -> Bool {
        firstMatch(of: unclosedToolFencePattern, in: text) != nil
    }

    /// Убрать незакрытый ```tool fence (до конца текста).
    static func removeUnclosedToolFence(_ text: String) -> String {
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
    static func containsInlineToolCall(_ text: String) -> Bool {
        guard text.contains("{"), text.contains("\"") else { return false }
        return firstMatch(of: inlineToolCallPattern, in: text) != nil
    }

    /// Убрать голые вызовы, сохранив prose вокруг них.
    static func removeInlineToolCalls(_ text: String) -> String {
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

    private static func firstMatch(of pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, options: [], range: range)
    }

    /// Есть ли в тексте спец-токены протокола вызова.
    static func containsSpecialTokenProtocol(_ text: String) -> Bool {
        guard text.contains("<|") else { return false }
        return firstMatch(of: tokenPattern, in: text) != nil
    }

    /// Целиком убирает блок `<|messagemodel…|> … <|…|>` (включая JSON внутри),
    /// затем подтирает оставшиеся одиночные спец-токены. Незакрытый
    /// `<|messagemodel…|>` — оборванный стримом вызов: после него прозы нет.
    /// Проза вокруг токенов не трогается.
    static func removeSpecialTokenBlocks(_ text: String) -> String {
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

    private static func collapseBlankLines(_ text: String) -> String {
        text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

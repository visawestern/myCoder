import Foundation

/// Обёртки `<tool_call>` и голые JSON-вызовы без обёртки: их исполнение уже
/// понимает, а в видимом тексте они только дублируют спойлер вызова.
extension ToolProtocolStripping {
    /// Убирает `<tool_call>…</tool_call>` и незакрытые блоки этого формата.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без обёрток и их JSON/XML-полезной нагрузки; проза
    ///   вокруг сохраняется.
    /// - What: сначала парные блоки, затем оставшиеся открытые теги вместе с
    ///   идущими сразу за ними вызовами. Закрывающий тег модели часто теряют
    ///   (owner screenshot 2026-12-05), поэтому незакрытый вариант — не
    ///   исключение, а штатная ветка.
    /// - Dependencies: `removeBlocks`, `removeUnclosedToolCallBlocks`.
    package static func removeToolCallBlocks(_ text: String) -> String {
        guard text.contains("<tool_call") else { return text }
        var out = removeBlocks(text, open: "<tool_call\\b[^>]*>", close: "</tool_call\\s*>")
        out = removeUnclosedToolCallBlocks(out)
        return out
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
    package static func removeNamedBareToolCalls(_ text: String) -> String {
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
    package static func removeLoneArgObjectFragments(_ text: String) -> String {
        isLoneArgObject(text) ? "" : text
    }

    /// Весь текст — один JSON-объект только из ключей аргументов тулов.
    ///
    /// - Input: кандидатный фрагмент (часть сообщения или тело fence).
    /// - Output: true для хвоста разорванного вызова вида `{"limit": 30}`.
    /// - What: сбалансированный объект на весь текст; все ключи — известные
    ///   аргументы; настоящий JSON с прочими ключами не матчится.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`.
    package static func isLoneArgObject(_ text: String) -> Bool {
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
    /// - Input: текст ответа модели.
    /// - Output: текст без объектов вызова с каноническим именем тула; обычный JSON
    ///   в прозе остаётся.
    /// - What: идёт по `{`, берёт сбалансированный объект (или незакрытый хвост до
    ///   конца строки/fence), удаляет его, если это вызов, и подбирает висящую
    ///   закрывающую скобку битой оболочки.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`, `parseSingleCall`,
    ///   `canonicalToolName`, `looksLikeToolCallObject`, `callRangeEnd`.
    package static func removeBareJSONToolCalls(_ text: String) -> String {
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

    /// Убрать salvaged голые write-вызовы (pretty-JSON с неэкранированными
    /// кавычками в содержимом), которые баланс скобок не осилил.
    ///
    /// - Input: текст ответа модели.
    /// - Output: текст без этих блоков; проза вокруг сохраняется.
    /// - What: удаляет ровно диапазоны, которые `salvageBareWriteCalls` признал вызовами.
    /// - Dependencies: `WebToolProtocolEmulator.salvageBareWriteCalls`, `collapseBlankLines`.
    package static func removeSalvagedBareWriteCalls(_ text: String) -> String {
        let salvaged = WebToolProtocolEmulator.salvageBareWriteCalls(in: text)
        guard !salvaged.isEmpty else { return text }
        var out = text
        for item in salvaged.reversed() {
            out.removeSubrange(item.range)
        }
        return collapseBlankLines(out)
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
    package static func looksLikeToolCallObject(_ object: String) -> Bool {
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
    package static func callRangeEnd(in text: String, from end: String.Index) -> String.Index {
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
}

import Foundation

/// Парсер XML-подобного протокола вызовов инструментов «DSML», который
/// часть моделей (DeepSeek V4.1 Flash / MiMo-style агенты) эмитят вместо
/// наших ```tool-блоков. Live-дефект 2026-11-09: чат завис на
/// `<｜DSML｜ invoke …>` — вызов не исполнялся, ответ показывался как текст.
///
/// Синтаксис (пример из живого чата):
///
///   <｜DSML｜ calls>
///     <｜DSML｜ invoke name="list_dir">
///       <｜DSML｜ parameter name="path" string="true">.</｜DSML｜ parameter>
///     </｜DSML｜ invoke>
///   </｜DSML｜ calls>
///
/// Парсер толерантен:
/// - к вариантам скобок: полнойширинные ｜DSML｜, обычные |DSML|, без скобок DSML;
/// - к отсутствию обёртки <calls> — серия одиночных <invoke> тоже работает;
/// - к HTML-entities в значениях (&amp; &lt; &gt; &quot; &#39;).
package enum DSMLToolCallParser {

    /// - Input: `text` — ответ модели с DSML-вызовами.
    /// - Output: разобранные вызовы инструментов.
    /// - What: нормализует полноширинную черту и парсит invoke-блоки.
    /// - Dependencies: `parseInvokeBodies`.
    package static func parseCalls(from text: String) -> [WebToolCall] {
        // Полнойшириная вертикальная черта (U+FF5C) → обычная |, чтобы
        // один паттерн покрывал все варианты скобок.
        let normalized = text.replacingOccurrences(of: "\u{FF5C}", with: "|")
        return parseInvokeBodies(in: normalized, original: text)
    }

    /// Найти все тела `<|DSML| invoke …>…</|DSML| invoke>`.
    /// - Input: `text` — String
    /// - Output: [WebToolCall]
    /// - What: Найти все тела `<|DSML| invoke …>…</|DSML| invoke>`.
    /// - Dependencies: `WebToolCall`, `NSRegularExpression`, `DSML`, `WebToolProtocolEmulator.canonicalToolName`
    private static func parseInvokeBodies(in text: String, original: String) -> [WebToolCall] {
        guard let regex = try? NSRegularExpression(
            pattern: "<\\|?DSML\\|?\\s+invoke\\s+([^>]*)>(.*?)</\\|?DSML\\|?\\s+invoke\\s*>",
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
            let strictPath = ListDirectoryPathArguments.isListDirectory(canonical)
            let source = strictPath ? (original as NSString).substring(with: match.range(at: 2)) : body
            calls.append(WebToolCall(name: canonical, arguments:
                parseParameterBodies(in: source, strictPath: strictPath)))
        }
        return calls
    }

    /// Извлечь параметры `<|DSML| parameter name="k" …>v</|DSML| parameter>`.
    /// - Input: `body` — String
    /// - Output: [String: String]
    /// - What: Извлечь параметры `<|DSML| parameter name="k" …>v</|DSML| parameter>`.
    /// - Dependencies: `NSRegularExpression`, `DSML`
    private static func parseParameterBodies(in body: String, strictPath: Bool) -> [String: String] {
        guard let regex = try? NSRegularExpression(
            pattern: "<[|｜]?DSML[|｜]?\\s+parameter\\s+([^>]*)>([\\s\\S]*?)</[|｜]?DSML[|｜]?\\s+parameter\\s*>",
            options: [.dotMatchesLineSeparators]) else { return [:] }
        let scanner = body as NSString
        var args: [String: String] = [:]
        for match in regex.matches(in: body, range: NSRange(location: 0, length: scanner.length))
        where match.numberOfRanges >= 3 {
            let openTag = scanner.substring(with: match.range(at: 1))
            let value = scanner.substring(with: match.range(at: 2))
            guard let key = attributeValue(named: "name", in: openTag) else { continue }
            if strictPath, ListDirectoryPathArguments.isPathAlias(key),
               let stringType = attributeValue(named: "string", in: openTag), stringType != "true" {
                args[ListDirectoryPathArguments.invalidMarker] = "1"
            } else {
                ListDirectoryPathArguments.record(decodeHTMLEntities(value), for: key, in: &args,
                                                  strictPath: strictPath)
            }
        }
        return args
    }

    /// Достать значение атрибута `name="…"` из открывающего тега.
    /// - Input: `name` — String, `openTag` — String
    /// - Output: String?
    /// - What: Достать значение атрибута `name="…"` из открывающего тега.
    /// - Dependencies: `NSRegularExpression.escapedPattern`, `NSRegularExpression`
    private static func attributeValue(named name: String, in openTag: String) -> String? {
        let pattern = "\(NSRegularExpression.escapedPattern(for: name))\\s*=\\s*\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: openTag, range: NSRange(location: 0, length: (openTag as NSString).length)),
              match.numberOfRanges >= 2 else { return nil }
        return (openTag as NSString).substring(with: match.range(at: 1))
    }

    /// Раскрыть HTML-entities в значениях параметров.
    ///
    /// - Input: значение параметра из разметки модели.
    /// - Output: значение с раскрытыми `&amp; &lt; &gt; &quot; &#39; &apos;`
    ///   и числовыми `&#NN;` / `&#xHH;`.
    /// - What: один проход слева направо, каждая сущность раскрывается
    ///   ровно один раз. Раньше `&amp;` раскрывалось первым (`&amp;lt;`
    ///   превращалось в `<`), а числовые сущности сдвигались по счёту
    ///   Character против UTF-16 и портили текст после эмодзи — аудит
    ///   2026-12-11, F20. Нераспознанный `&` остаётся как есть.
    /// - Dependencies: нет.
    package static func decodeHTMLEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        let named: [Substring: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"
        ]
        var out = ""
        var index = value.startIndex
        while index < value.endIndex {
            let character = value[index]
            guard character == "&",
                  let semicolon = value[index...].prefix(12).firstIndex(of: ";") else {
                out.append(character)
                index = value.index(after: index)
                continue
            }
            let name = value[value.index(after: index)..<semicolon]
            var decoded: String?
            if let text = named[name] {
                decoded = text
            } else if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let scalarValue = digits.first == "x" || digits.first == "X"
                    ? UInt32(digits.dropFirst(), radix: 16)
                    : UInt32(digits)
                if let scalarValue, let scalar = Unicode.Scalar(scalarValue) {
                    decoded = String(Character(scalar))
                }
            }
            if let decoded {
                out += decoded
                index = value.index(after: semicolon)
            } else {
                out.append(character)
                index = value.index(after: index)
            }
        }
        return out
    }
}

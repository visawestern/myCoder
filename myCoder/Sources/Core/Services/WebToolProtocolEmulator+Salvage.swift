import Foundation

extension WebToolProtocolEmulator {
    /// Толерантный разбор голого pretty-JSON write-вызова, который строгий
    /// парсер не берёт (live 2026-12-10, kitani/qwen): модель печатает
    /// `{"name":"write_file","args":{"path":…,"content":"…"}}` прямо в прозу,
    /// с сырыми переносами строк и неэкранированными кавычками внутри
    /// содержимого. Баланс скобок и JSONSerialization на таком входе ломаются:
    /// вызов утекал в пузырь сырым JSON и не исполнялся.
    ///
    /// - Input: весь текст ответа модели.
    /// - Output: восстановленные write-вызовы с диапазонами в исходном тексте (для стриппинга).
    /// - What: имя — regex по `{"name":…}`; кандидаты конца сегмента — все
    ///   строки из одной `}`/`},` до следующего вызова; берётся ПОСЛЕДНИЙ
    ///   кандидат со строгим структурным хвостом после закрывающей кавычки
    ///   content (`}` — плоская форма, `}}` — форма с args; F-MD-1: первая
    ///   строка `}` внутри сырого content раньше обрывала вызов частично и
    ///   исполнял усечённую запись); path — первое `"path": "…"`; content —
    ///   от кавычки после `"content":` до последней кавычки сегмента;
    ///   escape-последовательности `\\n/\\t/\\r/\\"/\\\\` разворачиваются.
    /// - Dependencies: `canonicalToolName`, `WebEmulatedTool.writeFile`.
    package static func salvageBareWriteCalls(in text: String) -> [(call: WebToolCall, range: Range<String.Index>)] {
        guard let regex = try? NSRegularExpression(pattern: "\\{\\s*\"name\"\\s*:\\s*\"([^\"]+)\"") else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .filter { $0.numberOfRanges >= 2 }
        var results: [(call: WebToolCall, range: Range<String.Index>)] = []
        for (matchIndex, match) in matches.enumerated() {
            guard let nameRange = Range(match.range(at: 1), in: text),
                  let canonical = canonicalToolName(String(text[nameRange])),
                  canonical == WebEmulatedTool.writeFile.rawValue,
                  let objectStart = Range(match.range(at: 0), in: text)
            else { continue }
            let bound: String.Index
            if matchIndex + 1 < matches.count,
               let nextStart = Range(matches[matchIndex + 1].range(at: 0), in: text) {
                bound = nextStart.lowerBound
            } else {
                bound = text.endIndex
            }
            var chosen: (path: String, content: String, end: String.Index)?
            let candidates = bareWriteSegmentEnds(in: text, from: objectStart.lowerBound, before: bound)
            for candidateEnd in candidates {
                let segment = text[objectStart.lowerBound..<candidateEnd]
                guard let path = firstQuotedValue(segment, key: "path"),
                      let rawContent = strictLastQuotedValue(segment, key: "content") else { continue }
                chosen = (path, rawContent, candidateEnd)
            }
            if chosen == nil {
                // Фолбэк (live-кейс): внешний закрывающий брейс отсутствует —
                // единственный кандидат даёт хвост из одной `}`. Принимаем его
                // только когда строгого кандидата нет вовсе (F-MD-1 цел).
                for candidateEnd in candidates {
                    let segment = text[objectStart.lowerBound..<candidateEnd]
                    guard let path = firstQuotedValue(segment, key: "path"),
                          let rawContent = strictLastQuotedValue(
                            segment, key: "content", allowSingleBraceTail: true) else { continue }
                    chosen = (path, rawContent, candidateEnd)
                }
            }
            guard let chosen else { continue }
            let call = WebToolCall(name: canonical, arguments: [
                "path": chosen.path,
                "content": unescapeSalvagedContent(chosen.content),
            ])
            results.append((call, objectStart.lowerBound..<chosen.end))
        }
        return results
    }

    /// - Input: текст, старт объекта вызова, граница следующего вызова.
    /// - Output: концы всех строк из одной `}`/`},` между стартом и границей.
    /// - What: построчный поиск строк-закрытий pretty-JSON; валидность
    ///   кандидата проверяет вызывающий строгим хвостом сегмента.
    /// - Dependencies: none.
    private static func bareWriteSegmentEnds(in text: String, from start: String.Index,
                                             before bound: String.Index) -> [String.Index] {
        var ends: [String.Index] = []
        var lineStart = start
        while lineStart < bound {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let line = String(text[lineStart..<lineEnd]).trimmingCharacters(in: .whitespaces)
            if line == "}" || line == "}," {
                ends.append(min(lineEnd, bound))
            }
            guard lineEnd < text.endIndex, lineEnd < bound else { break }
            lineStart = text.index(after: lineEnd)
        }
        return ends
    }

    /// - Input: сегмент вызова и ключ аргумента.
    /// - Output: значение первого `"key": "…"` или nil.
    /// - What: regex по первому вхождению ключа.
    /// - Dependencies: none.
    private static func firstQuotedValue(_ segment: Substring, key: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\"\(key)\"\\s*:\\s*\"([^\"]*)\"") else { return nil }
        let ns = segment as NSString
        guard let match = regex.firstMatch(in: String(segment),
                                           range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2,
              let value = substring(in: match, at: 1, of: ns) else { return nil }
        return value
    }

    /// - Input: сегмент вызова, ключ аргумента, режим хвоста.
    /// - Output: сырое значение от открывающей кавычки ключа до ПОСЛЕДНЕЙ
    ///   кавычки сегмента — только если суффикс после неё строго структурный:
    ///   `}` (плоская форма / фолбэк без внешнего брейса) или `}}` (форма с args)
    ///   с пробелами и необязательной запятой; иначе nil (F-MD-1: слабый суффикс
    ///   «только `},` и пробелы» пропускал сегмент, обрезанный по строке `}`
    ///   внутри content).
    /// - What: последнее значение ключа в pretty-JSON — его закрывающая
    ///   кавычка. Неэкранированные кавычки внутри значения остаются как есть.
    /// - Dependencies: none.
    private static func strictLastQuotedValue(_ segment: Substring, key: String,
                                              allowSingleBraceTail: Bool = false) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\"\(key)\"\\s*:\\s*\"") else { return nil }
        let ns = segment as NSString
        guard let match = regex.firstMatch(in: String(segment),
                                           range: NSRange(location: 0, length: ns.length)),
              let openRange = Range(match.range, in: segment) else { return nil }
        let contentStart = openRange.upperBound
        guard let closeQuote = segment[contentStart...].lastIndex(of: "\"") else { return nil }
        let suffix = String(segment[segment.index(after: closeQuote)...])
        let nested = segment[..<contentStart].contains("\"args\"") && !allowSingleBraceTail
        // ICU: фигурные скобки в шаблоне обязаны быть экранированы (\}),
        // иначе NSRegularExpression не компилируется и try? даёт nil.
        let pattern = nested ? #"^\s*\}\s*\}\s*,?\s*$"# : #"^\s*\}\s*,?\s*$"#
        guard let tail = try? NSRegularExpression(pattern: pattern),
              tail.firstMatch(in: suffix,
                              range: NSRange(location: 0, length: (suffix as NSString).length)) != nil else { return nil }
        return String(segment[contentStart..<closeQuote])
    }

    /// - Input: сырое содержимое salvaged-аргумента.
    /// - Output: содержимое с развёрнутыми escape-последовательностями.
    /// - What: `\\n/\\t/\\r/\\"/\\\\` разворачиваются; прочие `\\x` остаются как есть.
    /// - Dependencies: none.
    private static func unescapeSalvagedContent(_ raw: String) -> String {
        var out = ""
        var iterator = raw.makeIterator()
        while let ch = iterator.next() {
            if ch == "\\", let next = iterator.next() {
                switch next {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                default:
                    out.append("\\")
                    out.append(next)
                }
            } else {
                out.append(ch)
            }
        }
        return out
    }
}

import Foundation

/// Правила против «утрамбовки» кода (книга улучшений, п. 3.5).
///
/// Потолок 600 строк соблюдался сжатием: несколько инструкций в строке,
/// файлы на 570–600 строк. Ошибка — `;` между инструкциями; предупреждения
/// (не валят прогон) — файл длиннее 450 строк и функция длиннее 60 строк.
extension LintRules {

    /// Мягкий порог размера файла: дальше файл стоит делить по ответственности.
    static let softFileLines = 450
    /// Порог длины тела функции (строки от объявления до закрывающей скобки).
    static let maxFunctionLines = 60
    /// Правила-предупреждения: печатаются, но прогон не валят и в baseline не идут.
    static let warningRules: Set<String> = [
        "file-soft-lines", "function-max-lines", "try-question-unexplained"
    ]

    /// Состояние построчного сканера: код (глубина скобок внутри
    /// интерполяции) или строковый литерал (число `#` у raw-строки).
    private enum ScanContext {
        case code(parens: Int)
        case string(hashes: Int)
    }

    /// - Input: путь и строки исходника.
    /// - Output: нарушение на каждую строку кода с `;` между инструкциями.
    /// - What: одна инструкция в строке; `;` внутри строк, интерполяций и
    ///   комментариев не считается. Многострочные литералы и блоки
    ///   комментариев пропускаются через `sanitizedCode`.
    /// - Dependencies: `sanitizedCode`, `hasStatementSeparator`.
    static func statementsPerLine(path: String, lines: [String]) -> [LintViolation] {
        let code = sanitizedCode(lines: lines)
        return lines.indices.compactMap { index in
            guard !code[index].trimmingCharacters(in: .whitespaces).isEmpty,
                  hasStatementSeparator(lines[index]) else { return nil }
            return LintViolation(rule: "one-statement-per-line", path: path, line: index + 1,
                                 message: "several statements on one line; put each on its own line")
        }
    }

    /// - Input: одна строка исходника.
    /// - Output: true, если в коде строки есть `;`.
    /// - What: посимвольно отслеживает строки (в том числе raw `#"…"#`),
    ///   интерполяцию `\(…)` с вложенными строками и комментарий `//`.
    /// - Dependencies: `ScanContext`, `hashesFollow`.
    static func hasStatementSeparator(_ line: String) -> Bool {
        let chars = Array(line)
        var stack: [ScanContext] = [.code(parens: 0)]
        var index = 0
        while index < chars.count {
            let char = chars[index]
            switch stack[stack.count - 1] {
            case .code(let parens):
                if char == "/", index + 1 < chars.count, chars[index + 1] == "/" { return false }
                var quote = index
                while quote < chars.count, chars[quote] == "#" { quote += 1 }
                if quote < chars.count, chars[quote] == "\"" {
                    stack.append(.string(hashes: quote - index))
                    index = quote + 1
                    continue
                }
                if char == ";" { return true }
                if char == "(" {
                    stack[stack.count - 1] = .code(parens: parens + 1)
                } else if char == ")" {
                    if parens == 0, stack.count > 1 {
                        stack.removeLast()
                    } else {
                        stack[stack.count - 1] = .code(parens: max(0, parens - 1))
                    }
                }
                index += 1
            case .string(let hashes):
                if char == "\\", hashesFollow(chars, from: index + 1, count: hashes) {
                    let next = index + 1 + hashes
                    if next < chars.count, chars[next] == "(" {
                        stack.append(.code(parens: 0))
                        index = next + 1
                    } else {
                        index = hashes == 0 ? next + 1 : next
                    }
                    continue
                }
                if char == "\"", hashesFollow(chars, from: index + 1, count: hashes) {
                    stack.removeLast()
                    index += 1 + hashes
                    continue
                }
                index += 1
            }
        }
        return false
    }

    /// - Input: символы строки, позиция и число `#`.
    /// - Output: true, если с позиции идут ровно столько `#` (или 0).
    /// - What: граница raw-строки и её экранирования.
    /// - Dependencies: нет.
    private static func hashesFollow(_ chars: [Character], from start: Int, count: Int) -> Bool {
        guard count > 0 else { return true }
        guard start + count <= chars.count else { return false }
        return chars[start..<start + count].allSatisfy { $0 == "#" }
    }

    /// - Input: путь и строки файла.
    /// - Output: предупреждение, если строк больше 450 (но не больше 600 —
    ///   там уже ошибка `file-max-lines`).
    /// - What: мягкий сигнал делить файл по ответственности заранее.
    /// - Dependencies: `softFileLines`, `maxFileLines`.
    static func softFileLength(path: String, lines: [String]) -> [LintViolation] {
        guard lines.count > softFileLines, lines.count <= maxFileLines else { return [] }
        return [LintViolation(rule: "file-soft-lines", path: path, line: lines.count,
                              message: "\(lines.count) lines > \(softFileLines); split by responsibility")]
    }

    /// - Input: путь и строки исходника.
    /// - Output: предупреждение на каждую функцию длиннее 60 строк.
    /// - What: тело ищется подсчётом `{`/`}` в коде без строк и комментариев;
    ///   требование протокола без тела (до тела встретился другой `func`
    ///   или `}`) не считается.
    /// - Dependencies: `sanitizedCode`, `funcRegex`, `maxFunctionLines`.
    static func functionLength(path: String, lines: [String]) -> [LintViolation] {
        let code = sanitizedCode(lines: lines)
        var violations: [LintViolation] = []
        for (start, line) in code.enumerated() {
            let nsLine = line as NSString
            guard let match = funcRegex?.firstMatch(
                in: line, range: NSRange(location: 0, length: nsLine.length)),
                  match.numberOfRanges > 1,
                  let end = bodyEnd(code: code, declaration: start) else { continue }
            let length = end - start + 1
            if length > maxFunctionLines {
                let name = nsLine.substring(with: match.range(at: 1))
                violations.append(LintViolation(
                    rule: "function-max-lines", path: path, line: start + 1,
                    message: "func \(name) is \(length) lines > \(maxFunctionLines)"))
            }
        }
        return violations
    }

    /// - Input: код без строк и комментариев, индекс объявления функции.
    /// - Output: индекс строки с закрывающей скобкой тела или nil.
    /// - What: до открывающей `{` другой `func` или `}` означает объявление
    ///   без тела (требование протокола).
    /// - Dependencies: `funcRegex`.
    private static func bodyEnd(code: [String], declaration: Int) -> Int? {
        var depth = 0
        var started = false
        for index in declaration..<code.count {
            let line = code[index]
            if !started, index > declaration {
                let nsLine = line as NSString
                let nextFunc = funcRegex?.firstMatch(
                    in: line, range: NSRange(location: 0, length: nsLine.length)) != nil
                if nextFunc || (line.contains("}") && !line.contains("{")) { return nil }
            }
            for char in line {
                if char == "{" {
                    depth += 1
                    started = true
                } else if char == "}" {
                    depth -= 1
                }
            }
            if started, depth <= 0 { return index }
        }
        return nil
    }
}

import Foundation

/// Слово командной строки после снятия кавычек и экранирования (книга, п. 7.4).
package struct ShellWord: Equatable, Sendable {
    /// Текст слова без кавычек и обратных слэшей.
    package let text: String
    /// В слове есть незакавыченный шаблон (`*`, `?`, `[`, `{`) или подстановка
    /// (`$…`, обратные кавычки): какой путь получится, заранее не известно.
    package let isExpandable: Bool
    /// Слово начинается с незакавыченной `~`: шелл раскроет её в домашнюю папку.
    package let startsWithTilde: Bool

    /// - Input: текст слова и признаки раскрытия.
    /// - Output: слово.
    /// - What: хранит результат разбора одного слова.
    /// - Dependencies: нет.
    package init(text: String, isExpandable: Bool = false, startsWithTilde: Bool = false) {
        self.text = text
        self.isExpandable = isExpandable
        self.startsWithTilde = startsWithTilde
    }
}

/// Токен командной строки: слово, перенаправление или разделитель команд.
package enum ShellToken: Equatable, Sendable {
    case word(ShellWord)
    /// Оператор перенаправления: `>`, `>>`, `>|`, `&>`, `&>>`, `>&`, `<`, `<&`, `<<<`.
    case redirect(String)
    /// `;`, `&&`, `||`, `|`, `&`, скобки и перевод строки.
    case separator
}

/// Разбор командной строки shell на слова с учётом кавычек, экранирования,
/// перенаправлений и here-doc (их тело — данные, а не команды). Нужен, чтобы
/// путь `"my file.txt"` остался одним словом, а `> out.txt` был виден как
/// запись в файл (книга, п. 7.4).
package struct ShellWordTokenizer {
    /// Ожидаемый конец here-doc: разделитель и снятие ведущих табов (`<<-`).
    private struct HeredocMarker {
        let delimiter: String
        let stripsTabs: Bool
    }

    private let chars: [Character]
    private var index = 0
    private var tokens: [ShellToken] = []
    private var text = ""
    private var hasContent = false
    private var expandable = false
    private var tilde = false
    private var expectsHeredocDelimiter = false
    private var pendingStripsTabs = false
    private var heredocs: [HeredocMarker] = []

    /// - Input: командная строка.
    /// - Output: токенизатор в начале строки.
    /// - What: закрытый конструктор; снаружи используется `tokens(in:)`.
    /// - Dependencies: нет.
    private init(_ command: String) {
        chars = Array(command)
    }

    /// - Input: командная строка.
    /// - Output: токены в порядке появления.
    /// - What: единая точка входа разбора.
    /// - Dependencies: `run()`.
    package static func tokens(in command: String) -> [ShellToken] {
        var tokenizer = ShellWordTokenizer(command)
        tokenizer.run()
        return tokenizer.tokens
    }

    /// - Input: нет (состояние токенизатора).
    /// - Output: нет; заполняет `tokens`.
    /// - What: посимвольный проход: кавычки, экранирование, подстановки,
    ///   перенаправления, разделители и комментарии.
    /// - Dependencies: `readQuoted`, `readEscape`, `readExpansion`,
    ///   `readRedirect`, `readAmpersand`, `flushWord`, `skipHeredocBodies`.
    private mutating func run() {
        while index < chars.count {
            let ch = chars[index]
            switch ch {
            case "'", "\"":
                readQuoted(ch)
            case "\\":
                readEscape()
            case "$", "`":
                readExpansion()
            case ">", "<":
                readRedirect(ch)
            case "&":
                readAmpersand()
            case " ", "\t", "\r":
                flushWord()
                index += 1
            case "\n":
                flushWord()
                tokens.append(.separator)
                index += 1
                skipHeredocBodies()
            case ";", "|", "(", ")":
                flushWord()
                tokens.append(.separator)
                index += 1
            case "#" where !hasContent:
                skipComment()
            default:
                appendPlain(ch)
            }
        }
        flushWord()
    }

    /// - Input: обычный символ слова.
    /// - Output: нет; символ добавлен в текущее слово.
    /// - What: отмечает тильду в начале слова и шаблонные символы.
    /// - Dependencies: нет.
    private mutating func appendPlain(_ ch: Character) {
        if ch == "~", !hasContent { tilde = true }
        if ch == "*" || ch == "?" || ch == "[" || ch == "{" { expandable = true }
        text.append(ch)
        hasContent = true
        index += 1
    }

    /// - Input: открывающая кавычка (`'` или `"`).
    /// - Output: нет; содержимое добавлено в слово, индекс за закрывающей кавычкой.
    /// - What: одинарные кавычки буквальны; в двойных `\` экранирует
    ///   `"`, `\`, `$` и обратную кавычку, а `$`/обратная кавычка — подстановка.
    /// - Dependencies: нет.
    private mutating func readQuoted(_ quote: Character) {
        hasContent = true
        index += 1
        while index < chars.count, chars[index] != quote {
            let ch = chars[index]
            if quote == "\"", ch == "\\", index + 1 < chars.count,
               "\"\\$`".contains(chars[index + 1]) {
                text.append(chars[index + 1])
                index += 2
                continue
            }
            if quote == "\"", ch == "$" || ch == "`" { expandable = true }
            text.append(ch)
            index += 1
        }
        index += 1
    }

    /// - Input: нет (индекс стоит на `\`).
    /// - Output: нет; следующий символ добавлен буквально.
    /// - What: `\<перевод строки>` — продолжение строки, он не добавляется.
    /// - Dependencies: нет.
    private mutating func readEscape() {
        guard index + 1 < chars.count else {
            index += 1
            return
        }
        if chars[index + 1] != "\n" {
            text.append(chars[index + 1])
            hasContent = true
        }
        index += 2
    }

    /// - Input: нет (индекс стоит на `$` или обратной кавычке).
    /// - Output: нет; подстановка добавлена в слово как есть.
    /// - What: `$(…)`, `${…}`, `$имя`, обратные кавычки делают слово
    ///   нераскрываемым заранее; `$'…'` — буквальная ANSI-C строка; одиночный
    ///   `$` — обычный символ.
    /// - Dependencies: `readBalanced`, `readQuoted`, `peek`.
    private mutating func readExpansion() {
        let start = index
        if chars[index] == "`" {
            index += 1
            while index < chars.count, chars[index] != "`" { index += 1 }
            index = min(index + 1, chars.count)
            markExpansion(from: start)
            return
        }
        guard let next = peek(1) else {
            appendPlain("$")
            return
        }
        switch next {
        case "(":
            index += 1
            readBalanced(open: "(", close: ")")
        case "{":
            index += 1
            readBalanced(open: "{", close: "}")
        case "'":
            index += 1
            readQuoted("'")
            return
        case let ch where ch == "_" || ch.isLetter || ch.isNumber || "@*#?$!-".contains(ch):
            index += 2
            while index < chars.count, chars[index] == "_" || chars[index].isLetter || chars[index].isNumber {
                index += 1
            }
        default:
            appendPlain("$")
            return
        }
        markExpansion(from: start)
    }

    /// - Input: начало подстановки в строке.
    /// - Output: нет; исходный текст подстановки добавлен в слово.
    /// - What: слово с подстановкой не считается явным путём.
    /// - Dependencies: нет.
    private mutating func markExpansion(from start: Int) {
        text.append(contentsOf: chars[start..<min(index, chars.count)])
        hasContent = true
        expandable = true
    }

    /// - Input: открывающая и закрывающая скобки (индекс стоит на открывающей).
    /// - Output: нет; индекс за парной закрывающей скобкой.
    /// - What: учитывает вложенность; незакрытая скобка дочитывает строку.
    /// - Dependencies: нет.
    private mutating func readBalanced(open: Character, close: Character) {
        var depth = 0
        while index < chars.count {
            if chars[index] == open { depth += 1 }
            if chars[index] == close { depth -= 1 }
            index += 1
            if depth == 0 { return }
        }
    }

    /// - Input: первый символ оператора (`>` или `<`).
    /// - Output: нет; токен перенаправления добавлен.
    /// - What: цифры прямо перед оператором — номер дескриптора (`2>`), а не
    ///   слово; `<<`/`<<-` ждут разделитель here-doc; `<(…)`/`>(…)` —
    ///   подстановка процесса.
    /// - Dependencies: `flushWord`, `readBalanced`, `peek`.
    private mutating func readRedirect(_ first: Character) {
        if !text.isEmpty, !expandable, text.allSatisfy({ $0.isASCII && $0.isNumber }) {
            resetWord()
        } else {
            flushWord()
        }
        if peek(1) == "(" {
            let start = index
            index += 1
            readBalanced(open: "(", close: ")")
            markExpansion(from: start)
            return
        }
        if first == "<" {
            readInputRedirect()
            return
        }
        switch peek(1) ?? " " {
        case ">":
            emitRedirect(">>", length: 2)
        case "|":
            emitRedirect(">|", length: 2)
        case "&":
            emitRedirect(">&", length: 2)
        default:
            emitRedirect(">", length: 1)
        }
    }

    /// - Input: нет (индекс стоит на `<`).
    /// - Output: нет; токен ввода добавлен или ожидается разделитель here-doc.
    /// - What: `<<<` — строка-ввод, `<<`/`<<-` — here-doc, `<&` — копия
    ///   дескриптора, `<`/`<>` — ввод из файла.
    /// - Dependencies: `emitRedirect`, `peek`.
    private mutating func readInputRedirect() {
        if peek(1) == "<", peek(2) == "<" {
            emitRedirect("<<<", length: 3)
        } else if peek(1) == "<" {
            pendingStripsTabs = peek(2) == "-"
            index += pendingStripsTabs ? 3 : 2
            expectsHeredocDelimiter = true
        } else if peek(1) == "&" {
            emitRedirect("<&", length: 2)
        } else {
            emitRedirect("<", length: peek(1) == ">" ? 2 : 1)
        }
    }

    /// - Input: нет (индекс стоит на `&`).
    /// - Output: нет; добавлен разделитель или перенаправление `&>`/`&>>`.
    /// - What: `&&` и одиночный `&` разделяют команды.
    /// - Dependencies: `flushWord`, `emitRedirect`, `peek`.
    private mutating func readAmpersand() {
        flushWord()
        if peek(1) == ">" {
            emitRedirect(peek(2) == ">" ? "&>>" : "&>", length: peek(2) == ">" ? 3 : 2)
            return
        }
        tokens.append(.separator)
        index += peek(1) == "&" ? 2 : 1
    }

    /// - Input: оператор и его длина в символах.
    /// - Output: нет; токен добавлен, индекс сдвинут.
    /// - What: общий хвост всех перенаправлений.
    /// - Dependencies: нет.
    private mutating func emitRedirect(_ op: String, length: Int) {
        tokens.append(.redirect(op))
        index += length
    }

    /// - Input: смещение от текущего индекса.
    /// - Output: символ или nil за концом строки.
    /// - What: безопасный взгляд вперёд.
    /// - Dependencies: нет.
    private func peek(_ offset: Int) -> Character? {
        index + offset < chars.count ? chars[index + offset] : nil
    }

    /// - Input: нет (индекс стоит на `#` в начале слова).
    /// - Output: нет; индекс на переводе строки или в конце.
    /// - What: комментарий shell до конца строки не исполняется.
    /// - Dependencies: нет.
    private mutating func skipComment() {
        while index < chars.count, chars[index] != "\n" { index += 1 }
    }

    /// - Input: нет (индекс в начале строки после перевода строки).
    /// - Output: нет; тела ожидаемых here-doc пропущены.
    /// - What: строки до разделителя — данные команды, а не новые команды.
    /// - Dependencies: `heredocs`.
    private mutating func skipHeredocBodies() {
        while !heredocs.isEmpty {
            let marker = heredocs.removeFirst()
            while index < chars.count {
                let lineEnd = chars[index...].firstIndex(of: "\n") ?? chars.count
                var line = String(chars[index..<lineEnd])
                index = min(lineEnd + 1, chars.count)
                if marker.stripsTabs { line = String(line.drop(while: { $0 == "\t" })) }
                if line.trimmingCharacters(in: .whitespaces) == marker.delimiter { break }
            }
        }
    }

    /// - Input: нет (накопленное слово).
    /// - Output: нет; слово добавлено в токены или стало разделителем here-doc.
    /// - What: пустой буфер без кавычек словом не считается.
    /// - Dependencies: `resetWord`.
    private mutating func flushWord() {
        guard hasContent else { return }
        if expectsHeredocDelimiter {
            heredocs.append(HeredocMarker(delimiter: text, stripsTabs: pendingStripsTabs))
            expectsHeredocDelimiter = false
        } else {
            tokens.append(.word(ShellWord(text: text, isExpandable: expandable, startsWithTilde: tilde)))
        }
        resetWord()
    }

    /// - Input: нет.
    /// - Output: нет; буфер слова очищен.
    /// - What: сбрасывает текст и признаки текущего слова.
    /// - Dependencies: нет.
    private mutating func resetWord() {
        text = ""
        hasContent = false
        expandable = false
        tilde = false
    }
}

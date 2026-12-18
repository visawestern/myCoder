import Foundation

/// Result of splitting one shell command line into independently executable
/// subcommands.
package struct ShellCommandScan: Equatable {
    /// One element per command. `cd api && rm -rf x` yields two entries.
    package let subcommands: [[String]]
    /// True when the line redirects stdout/stderr (`>`, `>>`, `2>`). Such a
    /// command writes to the filesystem and is never read-only.
    package let hasOutputRedirection: Bool
    /// Bodies of command substitutions (`$(…)` and backticks). Each one is a
    /// full command that runs BEFORE the outer command, so both the read-only
    /// allowlist and the destructive classifier must inspect them.
    package let substitutions: [String]
    /// True when a quote is still open at the end of the line. The shell
    /// would refuse or reinterpret such a line, so callers must not treat
    /// it as safe (audit 2026-12-11, F02).
    package var hasUnterminatedQuote: Bool = false

    package init(subcommands: [[String]], hasOutputRedirection: Bool, substitutions: [String], hasUnterminatedQuote: Bool = false) {
        self.subcommands = subcommands
        self.hasOutputRedirection = hasOutputRedirection
        self.substitutions = substitutions
        self.hasUnterminatedQuote = hasUnterminatedQuote
    }

}

/// Quote-aware shell command scanner shared by the read-only allowlist
/// (`WebToolAccessGate`) and the destructive-command classifier
/// (`DestructiveCommandGuard.risk`). One parser means both checks agree on
/// what actually runs: `echo "rm -rf /"` is a single `echo`, while
/// `cd api && rsync --delete …` is two commands.
package enum ShellCommandScanner {

    /// Wrappers that only execute the command that follows them. The real
    /// command starts after these words (and their flags/assignments).
    private static let transparentPrefixes: Set<String> = [
        "sudo", "doas", "env", "time", "nice", "xargs", "npx", "bunx",
        // Shell builtins that just run the next word (audit 2026-12-11, F04).
        "command", "exec", "builtin", "nohup",
        // T1 (ревью 2026-12-13): обёртки, которые тоже просто запускают
        // следующую команду. `timeout 5 rm -rf x` и `caffeinate rm …`
        // проходили мимо классификатора, потому что командой считалась
        // сама обёртка.
        "timeout", "gtimeout", "arch", "caffeinate", "stdbuf", "unbuffer",
    ]

    /// Флаги со значением у отдельных обёрток. Общий список им не подходит:
    /// `-t` у `xargs` — флаг без значения, а у `caffeinate` — со значением.
    private static let wrapperFlagsWithValue: [String: Set<String>] = [
        "caffeinate": ["-t", "-w"],
        "timeout": ["-s", "--signal", "-k", "--kill-after"],
        "gtimeout": ["-s", "--signal", "-k", "--kill-after"],
        "stdbuf": ["-i", "-o", "-e"],
    ]

    /// Обёртки, у которых перед командой стоит обязательный аргумент
    /// (длительность у `timeout 5 cmd`).
    private static let wrapperPositionalArguments: [String: Int] = [
        "timeout": 1, "gtimeout": 1,
    ]

    /// Присваивание переменной окружения в начале команды (`FOO=1 cmd`).
    ///
    /// - Input: токен.
    /// - Output: true для `ИМЯ=значение` с допустимым именем переменной.
    /// - What: T1 — `FOO=1 rm -rf x` раньше считался командой `FOO=1`.
    /// - Dependencies: нет.
    package static func isAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
        let name = token[..<eq]
        guard let first = name.first, first == "_" || first.isLetter else { return false }
        return name.allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    /// Flags that consume the next token as their value. Needed so
    /// `nice -n 10 rm …` and `env -u NAME rm …` still find `rm`.
    private static let flagsWithValue: Set<String> = [
        "-n", "-u", "-I", "-P", "-L", "-s", "--max-args", "--max-procs",
        "--delimiter", "--replace", "--user", "--group",
    ]

    /// Splits `command` into subcommands, respecting single quotes, double
    /// quotes and backticks. Quotes themselves are dropped from tokens so
    /// flags like `sed -i` are still recognised. Command substitutions
    /// (`$(…)`, backticks) are collected separately — they execute before the
    /// outer command and must be classified too.
    ///
    /// - Input: полная командная строка.
    /// - Output: подкоманды + признак перенаправления + подстановки +
    ///   признак незакрытой кавычки.
    /// - What: разбор как в zsh/bash: `\` экранирует следующий символ (вне
    ///   одинарных кавычек), `$'…'` — ANSI-C строка, `<(…)`, `>(…)`, `=(…)` —
    ///   подстановки процессов. Без этого `echo \"; python3 …; echo \"`
    ///   выглядел одной командой `echo` (аудит 2026-12-11, F02).
    /// - Dependencies: нет (чистый разбор строки).
    package static func scan(_ command: String) -> ShellCommandScan {
        let chars = Array(command)
        var index = 0
        var inQuote: Character?
        var current = ""
        var words: [String] = []
        var subcommands: [[String]] = []
        var substitutions: [String] = []
        var hasOutputRedirection = false
        var hasUnterminatedQuote = false

        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет непустое накопленное слово в `words` и очищает буфер.
        /// - Dependencies: `current`, `words`.
        func flushWord() {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { words.append(trimmed) }
            current = ""
        }
        /// - Input: нет.
        /// - Output: нет.
        /// - What: сбрасывает слово и, если накопились слова, добавляет подкоманду.
        /// - Dependencies: `flushWord`, `words`, `subcommands`.
        func flushSubcommand() {
            flushWord()
            if !words.isEmpty {
                subcommands.append(words)
                words = []
            }
        }

        /// Reads the body of `$(…)`; `index` points at `$`. Nested
        /// parentheses are balanced, quotes inside are respected.
        /// - Input: нет
        /// - Output: String
        /// - What: Reads the body of `$(…)`; `index` points at `$`. Nested parentheses are balanced, quotes inside are respected.
        /// - Dependencies: нет
        func readDollarParen() -> String {
            var depth = 1
            var inner = ""
            var innerQuote: Character?
            index += 2
            while index < chars.count {
                let ch = chars[index]
                if let quote = innerQuote {
                    if ch == quote { innerQuote = nil }
                    inner.append(ch)
                    index += 1
                    continue
                }
                if ch == "'" || ch == "\"" {
                    innerQuote = ch
                    inner.append(ch)
                    index += 1
                    continue
                }
                if ch == "(" { depth += 1 }
                if ch == ")" {
                    depth -= 1
                    if depth == 0 {
                        index += 1
                        break
                    }
                }
                inner.append(ch)
                index += 1
            }
            return inner
        }

        /// Reads the body of a backtick substitution.
        /// - Input: нет
        /// - Output: String
        /// - What: Reads the body of a backtick substitution.
        /// - Dependencies: нет
        func readBacktick() -> String {
            var inner = ""
            index += 1
            while index < chars.count, chars[index] != "`" {
                inner.append(chars[index])
                index += 1
            }
            if index < chars.count {
                index += 1   // closing backtick
            } else {
                hasUnterminatedQuote = true
            }
            return inner
        }

        /// - Input: `index` указывает на `$` перед `'`.
        /// - Output: содержимое ANSI-C строки `$'…'` (escape-последовательности
        ///   сохраняются как есть); `index` сдвинут за закрывающую кавычку.
        /// - What: `\'` внутри не закрывает строку.
        /// - Dependencies: нет.
        func readAnsiCString() -> String {
            var inner = ""
            index += 2
            while index < chars.count, chars[index] != "'" {
                if chars[index] == "\\", index + 1 < chars.count {
                    inner.append(chars[index])
                    inner.append(chars[index + 1])
                    index += 2
                    continue
                }
                inner.append(chars[index])
                index += 1
            }
            if index < chars.count {
                index += 1   // closing quote
            } else {
                hasUnterminatedQuote = true
            }
            return inner
        }

        while index < chars.count {
            let ch = chars[index]
            if let quote = inQuote {
                // Single quotes are literal; double quotes still execute
                // substitutions.
                if quote == "\"", ch == "\\", index + 1 < chars.count {
                    // Inside double quotes `\` escapes only `"`, `\`, `$`
                    // and the backtick; elsewhere it stays literal.
                    let next = chars[index + 1]
                    if next == "\"" || next == "\\" || next == "$" || next == "`" {
                        current.append(next)
                        index += 2
                        continue
                    }
                    if next == "\n" {
                        index += 2
                        continue
                    }
                }
                if ch == quote {
                    inQuote = nil
                    index += 1
                    continue
                }
                if quote == "\"", ch == "$", index + 1 < chars.count,
                   chars[index + 1] == "(" {
                    let inner = readDollarParen()
                    substitutions.append(inner)
                    current.append("$(\(inner))")
                    continue
                }
                if quote == "\"", ch == "`" {
                    let inner = readBacktick()
                    substitutions.append(inner)
                    current.append("$(\(inner))")
                    continue
                }
                current.append(ch)
                index += 1
                continue
            }
            if ch == "\\" {
                // Outside quotes a backslash makes the next character
                // literal; `\<newline>` is a line continuation.
                if index + 1 < chars.count {
                    if chars[index + 1] != "\n" { current.append(chars[index + 1]) }
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            if ch == "$", index + 1 < chars.count, chars[index + 1] == "'" {
                current.append(readAnsiCString())
                continue
            }
            if ch == "<" || ch == ">" || (ch == "=" && current.isEmpty),
               index + 1 < chars.count, chars[index + 1] == "(" {
                // Process substitution: the body is a full command that runs
                // alongside this one. `>(…)` also writes, so it counts as
                // output redirection.
                if ch == ">" { hasOutputRedirection = true }
                let inner = readDollarParen()
                substitutions.append(inner)
                current.append("$(\(inner))")
                continue
            }
            if ch == "'" || ch == "\"" {
                inQuote = ch
                index += 1
                continue
            }
            if ch == "`" {
                let inner = readBacktick()
                substitutions.append(inner)
                current.append("$(\(inner))")
                continue
            }
            if ch == "$", index + 1 < chars.count, chars[index + 1] == "(" {
                let inner = readDollarParen()
                substitutions.append(inner)
                current.append("$(\(inner))")
                continue
            }
            if ch == ">" {
                hasOutputRedirection = true
                index += 1
                continue
            }
            if ch == "&" || ch == ";" || ch == "|" || ch == "\n" {
                flushSubcommand()
                index += 1
                continue
            }
            if ch == " " || ch == "\t" {
                flushWord()
                index += 1
                continue
            }
            current.append(ch)
            index += 1
        }
        flushSubcommand()
        if inQuote != nil { hasUnterminatedQuote = true }

        return ShellCommandScan(
            subcommands: subcommands,
            hasOutputRedirection: hasOutputRedirection,
            substitutions: substitutions,
            hasUnterminatedQuote: hasUnterminatedQuote
        )
    }

    /// Index of the command that actually runs after transparent prefixes:
    /// `sudo rm …` → 1, `env FOO=1 rm …` → 2, `nice -n 10 rm …` → 3,
    /// `xargs -0 rm …` → 2, `npx prisma …` → 1, `FOO=1 rm …` → 1,
    /// `timeout 5 rm …` → 2, `/usr/bin/env rm …` → 1.
    ///
    /// Вход: токены одной подкоманды.
    /// Выход: индекс реальной команды или nil, если команды нет (голый
    /// `xargs` по умолчанию запускает `echo`).
    /// Зависимости: нет.
    /// - Input: `words` — [String]
    /// - Output: Int?
    /// - What: Index of the command that actually runs after transparent prefixes: `sudo rm …` → 1, `env FOO=1 rm …` → 2, `nice -n 10 rm …` → 3, `xargs -0 rm …` → 2, `npx prisma …` → 1, `FOO=1 rm …` → 1, `timeout 5 rm …` → 2, `/usr/bin/env rm …` → 1.
    /// - Dependencies: нет
    package static func effectiveCommandIndex(in words: [String]) -> Int? {
        var index = 0
        // T1: `FOO=1 BAR=2 rm …` — присваивания перед командой не команда.
        while index < words.count, isAssignment(words[index]) { index += 1 }
        // `/usr/bin/env`, `/usr/bin/sudo` — обёртка узнаётся по имени файла.
        let prefixName: (String) -> String = { ($0 as NSString).lastPathComponent.lowercased() }
        while index < words.count, transparentPrefixes.contains(prefixName(words[index])) {
            let prefix = prefixName(words[index])
            let valueFlags = wrapperFlagsWithValue[prefix] ?? flagsWithValue
            var positionals = wrapperPositionalArguments[prefix] ?? 0
            index += 1
            while index < words.count {
                let token = words[index]
                if token.hasPrefix("-") {
                    index += valueFlags.contains(token) ? 2 : 1
                    continue
                }
                // `env FOO=1 cmd` — assignments are not the command.
                if prefix == "env", isAssignment(token) {
                    index += 1
                    continue
                }
                if positionals > 0 {
                    positionals -= 1
                    index += 1
                    continue
                }
                break
            }
            while index < words.count, isAssignment(words[index]) { index += 1 }
        }
        return index < words.count ? index : nil
    }
}

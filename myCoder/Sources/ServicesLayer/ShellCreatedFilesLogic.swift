import Foundation

import MyCoderCore

/// Пути файлов, которые shell-команда явно создаёт или перезаписывает
/// (книга, п. 7.4): цели перенаправлений `>`/`>>`, `tee`, `touch`, назначения
/// `cp`/`mv`/`ln`, значения `-o`/`--output`, архивы `tar`/`zip`, `dd of=`.
/// Это лишь кандидаты: файл попадает в результаты хода только после проверки,
/// что он действительно существует.
package enum ShellCreatedFilesLogic {

    /// Команды, у которых `-o` — файл вывода (у `grep`, `ls`, `ssh` — нет).
    static let outputFlagCommands: Set<String> = [
        "curl", "gcc", "g++", "cc", "c++", "clang", "clang++", "swiftc",
        "rustc", "go", "pandoc", "sort", "ld", "nasm",
    ]
    /// Длинные флаги файла вывода, общие для разных утилит.
    static let longOutputFlags: Set<String> = [
        "--output", "--out", "--outfile", "--out-file", "--output-file", "--output-document",
    ]
    /// Команды, последний аргумент которых — файл результата.
    static let lastArgumentCommands: Set<String> = ["ffmpeg", "magick", "convert"]
    /// Копирование/перемещение: последний аргумент — назначение.
    static let copyCommands: Set<String> = ["cp", "mv", "ln", "install", "ditto", "rsync"]
    /// Флаги копирования, принимающие значение (`-m 644`, `-S .bak`).
    static let copyValueFlags: Set<String> = [
        "-S", "-m", "-o", "-g", "-e", "--suffix", "--mode", "--owner", "--group",
    ]
    /// Перенаправления, которые пишут в файл.
    static let writingRedirects: Set<String> = [">", ">>", ">|", "&>", "&>>"]

    /// - Input: командная строка и домашняя папка (для `~/…`).
    /// - Output: уникальные пути-кандидаты в порядке появления: абсолютные или
    ///   относительные от папки, где запущена команда (корень проекта).
    /// - What: учитывает `cd` внутри строки; слова с подстановками и шаблонами
    ///   не считаются явным путём; после `cd` в неизвестную папку
    ///   относительные пути пропускаются.
    /// - Dependencies: `ShellWordTokenizer`, `segments`, `parse`,
    ///   `createdArguments`, `resolve`.
    package static func candidatePaths(in command: String, homeDirectory: String) -> [String] {
        var cwd: String? = ""
        var result: [String] = []
        for segment in segments(ShellWordTokenizer.tokens(in: command)) {
            let parsed = parse(segment)
            if let first = parsed.words.first?.text, first == "cd" || first == "pushd" {
                let target = parsed.words.dropFirst().first(where: { !$0.text.hasPrefix("-") })
                cwd = target.flatMap { resolve($0, cwd: cwd, homeDirectory: homeDirectory) }
                continue
            }
            for word in parsed.targets + createdArguments(parsed.words) {
                guard let path = resolve(word, cwd: cwd, homeDirectory: homeDirectory),
                      !result.contains(path) else { continue }
                result.append(path)
            }
        }
        return result
    }

    /// - Input: токены всей строки.
    /// - Output: токены отдельных команд (между разделителями).
    /// - What: пустые куски отбрасываются.
    /// - Dependencies: `ShellToken`.
    static func segments(_ tokens: [ShellToken]) -> [[ShellToken]] {
        var result: [[ShellToken]] = []
        var current: [ShellToken] = []
        for token in tokens {
            if token == .separator {
                if !current.isEmpty { result.append(current) }
                current = []
            } else {
                current.append(token)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// - Input: токены одной команды.
    /// - Output: слова команды и цели перенаправлений записи.
    /// - What: `>&1`, `2>&-` — копия дескриптора, не файл; цель ввода `<`
    ///   (и строка `<<<`) просто пропускается.
    /// - Dependencies: `writingRedirects`.
    static func parse(_ segment: [ShellToken]) -> (words: [ShellWord], targets: [ShellWord]) {
        var words: [ShellWord] = []
        var targets: [ShellWord] = []
        var pendingRedirect: String?
        for token in segment {
            switch token {
            case .redirect(let op):
                pendingRedirect = op
            case .word(let word):
                guard let op = pendingRedirect else {
                    words.append(word)
                    continue
                }
                pendingRedirect = nil
                let isDescriptor = word.text == "-" || word.text.allSatisfy { $0.isASCII && $0.isNumber }
                if writingRedirects.contains(op) || (op == ">&" && !isDescriptor) {
                    targets.append(word)
                }
            case .separator:
                pendingRedirect = nil
            }
        }
        return (words, targets)
    }

    /// - Input: слова одной команды.
    /// - Output: слова, которые эта команда явно создаёт как файлы.
    /// - What: находит настоящую команду после обёрток (`sudo`, `env A=1`)
    ///   и разбирает её аргументы по правилам известных утилит.
    /// - Dependencies: `ShellCommandScanner.effectiveCommandIndex`,
    ///   `outputOptionValues`, `positionals`, `copyDestinations`,
    ///   `tarArchive`, `zipArchive`.
    static func createdArguments(_ words: [ShellWord]) -> [ShellWord] {
        guard let start = ShellCommandScanner.effectiveCommandIndex(in: words.map(\.text)) else {
            return []
        }
        let name = (words[start].text as NSString).lastPathComponent.lowercased()
        let args = Array(words[(start + 1)...])
        var found = outputOptionValues(args, command: name)
        switch name {
        case "touch":
            found += positionals(args, valueFlags: ["-t", "-r", "-d", "-A"])
        case "tee":
            found += positionals(args, valueFlags: [])
        case "dd":
            found += args.compactMap { word in
                word.text.hasPrefix("of=") ? derived(word, text: String(word.text.dropFirst(3))) : nil
            }
        case "tar":
            found += tarArchive(args)
        case "zip":
            found += zipArchive(args)
        default:
            if copyCommands.contains(name) { found += copyDestinations(args) }
            if lastArgumentCommands.contains(name) {
                found += positionals(args, valueFlags: []).suffix(1)
            }
        }
        return found
    }

    /// - Input: аргументы команды и имя команды.
    /// - Output: значения флагов файла вывода.
    /// - What: `--output x`, `--output=x` у любой утилиты; `-o x`/`-ox` у
    ///   компиляторов и `curl`; `-O x` у `wget`.
    /// - Dependencies: `longOutputFlags`, `outputFlagCommands`, `derived`.
    static func outputOptionValues(_ args: [ShellWord], command: String) -> [ShellWord] {
        let shortFlag: String? = command == "wget" ? "-O" : (outputFlagCommands.contains(command) ? "-o" : nil)
        var values: [ShellWord] = []
        var index = 0
        while index < args.count {
            let text = args[index].text
            let separate = longOutputFlags.contains(text) || text == shortFlag
            if separate, index + 1 < args.count {
                values.append(args[index + 1])
                index += 2
                continue
            }
            if let eq = text.firstIndex(of: "="), longOutputFlags.contains(String(text[..<eq])) {
                values.append(derived(args[index], text: String(text[text.index(after: eq)...])))
            } else if let shortFlag, text.hasPrefix(shortFlag), text.count > shortFlag.count {
                values.append(derived(args[index], text: String(text.dropFirst(shortFlag.count))))
            }
            index += 1
        }
        return values
    }

    /// - Input: аргументы и флаги, у которых есть значение.
    /// - Output: позиционные аргументы (не флаги и не их значения).
    /// - What: после `--` все аргументы позиционные.
    /// - Dependencies: нет.
    static func positionals(_ args: [ShellWord], valueFlags: Set<String>) -> [ShellWord] {
        var result: [ShellWord] = []
        var index = 0
        var flagsEnded = false
        while index < args.count {
            let text = args[index].text
            if !flagsEnded, text == "--" {
                flagsEnded = true
            } else if !flagsEnded, text.hasPrefix("-"), text.count > 1 {
                if valueFlags.contains(text) { index += 1 }
            } else {
                result.append(args[index])
            }
            index += 1
        }
        return result
    }

    /// - Input: аргументы `cp`/`mv`/`ln`/`install`/`ditto`/`rsync`.
    /// - Output: назначение и пути «назначение/имя источника».
    /// - What: назначение может быть файлом или папкой — оба варианта
    ///   отдаются кандидатами, проверка существования выберет настоящий;
    ///   `-t папка` задаёт назначение явно.
    /// - Dependencies: `positionals`, `copyValueFlags`, `derived`.
    static func copyDestinations(_ args: [ShellWord]) -> [ShellWord] {
        var targetDirectory: ShellWord?
        var rest: [ShellWord] = []
        var index = 0
        while index < args.count {
            let text = args[index].text
            if text == "-t" || text == "--target-directory", index + 1 < args.count {
                targetDirectory = args[index + 1]
                index += 2
                continue
            }
            if text.hasPrefix("--target-directory=") {
                targetDirectory = derived(args[index], text: String(text.dropFirst("--target-directory=".count)))
            } else {
                rest.append(args[index])
            }
            index += 1
        }
        var sources = positionals(rest, valueFlags: copyValueFlags)
        let destination: ShellWord
        if let targetDirectory {
            destination = targetDirectory
        } else {
            guard sources.count >= 2, let last = sources.popLast() else { return [] }
            destination = last
        }
        let base = destination.text.hasSuffix("/") ? String(destination.text.dropLast()) : destination.text
        let nested = sources.map { source in
            ShellWord(text: base + "/" + (source.text as NSString).lastPathComponent,
                      isExpandable: destination.isExpandable || source.isExpandable,
                      startsWithTilde: destination.startsWithTilde)
        }
        return [destination] + nested
    }

    /// - Input: аргументы `tar`.
    /// - Output: файл архива, если `tar` его создаёт или дополняет.
    /// - What: режим `c`/`r`/`u` (`-czf`, `czf`, `--create`), файл — после
    ///   буквы `f` или в `--file`.
    /// - Dependencies: `derived`.
    static func tarArchive(_ args: [ShellWord]) -> [ShellWord] {
        var creates = false
        var archive: ShellWord?
        var index = 0
        while index < args.count {
            let text = args[index].text
            if text == "--create" || text == "--append" || text == "--update" {
                creates = true
            } else if text.hasPrefix("--file=") {
                archive = derived(args[index], text: String(text.dropFirst("--file=".count)))
            } else if text == "--file", index + 1 < args.count {
                archive = args[index + 1]
                index += 1
            } else if !text.hasPrefix("--"), index == 0 || text.hasPrefix("-") {
                let letters = text.drop(while: { $0 == "-" })
                if letters.contains("c") || letters.contains("r") || letters.contains("u") { creates = true }
                if letters.last == "f", index + 1 < args.count {
                    archive = args[index + 1]
                    index += 1
                }
            }
            index += 1
        }
        return creates ? [archive].compactMap { $0 } : []
    }

    /// - Input: аргументы `zip`.
    /// - Output: архив (первый позиционный) и он же с `.zip`, если
    ///   расширение не указано — `zip` добавляет его сам.
    /// - What: остальные позиционные — входные файлы.
    /// - Dependencies: `positionals`, `derived`.
    static func zipArchive(_ args: [ShellWord]) -> [ShellWord] {
        guard let archive = positionals(args, valueFlags: ["-b", "-n", "-t", "-tt", "-P"]).first else {
            return []
        }
        if archive.text.lowercased().hasSuffix(".zip") { return [archive] }
        return [archive, derived(archive, text: archive.text + ".zip")]
    }

    /// - Input: исходное слово и новый текст (часть слова).
    /// - Output: слово с теми же признаками раскрытия.
    /// - What: `--output=~/a` раскрывается шеллом, как и отдельное слово.
    /// - Dependencies: нет.
    static func derived(_ word: ShellWord, text: String) -> ShellWord {
        ShellWord(text: text,
                  isExpandable: word.isExpandable,
                  startsWithTilde: word.startsWithTilde || text.hasPrefix("~/"))
    }

    /// - Input: слово, текущая папка команды (nil — неизвестна) и домашняя папка.
    /// - Output: путь (абсолютный или от корня проекта) или nil.
    /// - What: отбрасывает подстановки, `-`, устройства `/dev/…`, `~user`;
    ///   раскрывает `~/`; относительный путь приклеивает к текущей папке.
    /// - Dependencies: нет.
    static func resolve(_ word: ShellWord, cwd: String?, homeDirectory: String) -> String? {
        let text = word.text
        guard !word.isExpandable, !text.isEmpty, text != "-", !text.hasPrefix("/dev/") else {
            return nil
        }
        if word.startsWithTilde {
            if text == "~" { return homeDirectory }
            guard text.hasPrefix("~/") else { return nil }
            return homeDirectory + "/" + String(text.dropFirst(2))
        }
        if text.hasPrefix("/") { return text }
        guard let cwd else { return nil }
        return cwd.isEmpty ? text : cwd + "/" + text
    }
}

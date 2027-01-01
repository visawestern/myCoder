import Foundation

import MyCoderCore
import MyCoderStorage
/// Защита от крайне разрушительных shell-команд (audit A5). Full access
/// разрешал исполнять `rm -rf /`, форматирование дисков, перезагрузку и
/// fork-бомбы без каких-либо преград. Этот guard — чистая функция: по команде
/// возвращает причину блокировки или nil. Он блокирует только КАТАСТРОФИЧЕСКИЕ
/// паттерны; обычные команды (включая `rm -rf ./build`, `git reset --hard`,
/// `pkill`) проходят без изменений.
package enum DestructiveCommandGuard {

    /// Проверяет команду на разрушительные паттерны.
    ///
    /// Вход: полная shell-команда и папка проекта (пустая — без исключения).
    /// Выход: RU-причина блокировки или nil.
    /// Зависимости: `isWithinProject` (удаление внутри проекта не блокируется).
    /// - Input: command, projectRoot and optional explicit home for path classification.
    /// - Output: String?
    /// - What: Проверяет команду на разрушительные паттерны.
    /// - Dependencies: нет
    package static func blockReason(for command: String, projectRoot: String = "",
                                    home: String? = nil) -> String? {
        // Чистим кавычки/скобки по всем токенам (F-TRT-11): раньше проверка
        // `contains("rm")` смотрела сырые токены, и `bash -c 'rm -rf /'`
        // проходила (`'rm` ≠ `rm`).
        // T3: `;`, `|` и `&` всегда отдельные токены — иначе `x;rm` слипался,
        // а `;` после чистки токена пропадал, и границы подкоманд терялись.
        let spaced = command
            .replacingOccurrences(of: ";", with: " && ")
            .replacingOccurrences(of: "|", with: " | ")
            .replacingOccurrences(of: "&", with: " & ")
        let tokens = normalizedTokens(spaced)
            .map(cleanToken)
            .filter { !$0.isEmpty }

        if let reason = rootDeletionReason(tokens, projectRoot: projectRoot, home: home) { return reason }
        if let reason = deviceWipeReason(tokens) { return reason }
        if let reason = systemPowerReason(tokens) { return reason }
        if let reason = forkBombReason(command) { return reason }
        return nil
    }

    /// Нормализует команду: lowercase, коллапс пробелов, снятие sudo/doas/env.
    ///
    /// Вход: команда. Выход: массив токенов.
    /// Зависимости: нет.
    /// - Input: `command` — String
    /// - Output: [String]
    /// - What: Нормализует команду: lowercase, коллапс пробелов, снятие sudo/doas/env.
    /// - Dependencies: нет
    private static func normalizedTokens(_ command: String) -> [String] {
        var value = command.lowercased()
        value = value.replacingOccurrences(of: "\n", with: " ")
        // Экранированные пробелы (`rm\ -rf\ /`) не должны прятать токены.
        value = value.replacingOccurrences(of: "\\ ", with: " ")
        // Табы и переводы каретки — такие же разделители, как пробел (F04).
        value = value.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
            .joined(separator: " ")
        var changed = true
        while changed {
            changed = false
            for prefix in ["sudo ", "doas ", "env ", "command ", "exec ", "builtin ", "nohup "] {
                if value.hasPrefix(prefix) {
                    value = String(value.dropFirst(prefix.count))
                    changed = true
                }
            }
        }
        return value.split(separator: " ").map(String.init)
    }

    /// Блокирует удаление корня, домашней или системной папки через
    /// `rm -rf`/`rm -fr`/`rm -r -f` (+ `--recursive --force`).
    ///
    /// Вход: токены команды и папка проекта. Выход: причина или nil.
    /// Зависимости: `isWithinProject`.
    /// - Input: tokens, projectRoot, and optional explicit home.
    /// - Output: String?
    /// - What: Блокирует удаление корня, домашней или системной папки через `rm -rf`/`rm -fr`/`rm -r -f` (+ `--recursive --force`).
    /// - Dependencies: `Deleting`
    private static func rootDeletionReason(_ tokens: [String], projectRoot: String,
                                           home: String?) -> String? {
        guard tokens.contains(where: { commandBaseName($0) == "rm" }) else { return nil }
        // Слипшиеся кластеры коротких флагов: -rfv, -frba и т.п. (F-TRT-11).
        let recursive = tokens.contains(where: { $0.hasPrefix("-rf") || $0.hasPrefix("-fr") })
            || (tokens.contains("-r") && tokens.contains("-f"))
            || (tokens.contains("--recursive") && tokens.contains("--force"))
        guard recursive else { return nil }
        // No project means no exception; it need not resolve a person's home.
        // Nonempty production scopes keep the existing default home semantics.
        let projectHome = projectRoot.isEmpty ? "" : (home ?? NSHomeDirectory())

        // `cd / && rm -rf *` не содержит токена `/` рядом с rm, но удаляет
        // всё содержимое корня. Проверяем цель перехода и маску удаления.
        if let chdirIndex = tokens.firstIndex(of: "cd"),
           tokens.count > chdirIndex + 1 {
            let target = cleanToken(tokens[chdirIndex + 1])
            let insideProject = isWithinProject(target, projectRoot: projectRoot, home: projectHome, allowRoot: true)
            let deletesEverything = tokens.contains("*") || tokens.contains("./*")
                || tokens.contains("*.") || tokens.contains("/*")
            if deletesEverything {
                if target == "/" || target == "//" { return rootReason }
                if isSystemPath(target), !insideProject {
                    return "Deleting system directory \(target) is blocked (destructive command)."
                }
            }
        }

        // T3 (ревью 2026-12-13): цели удаления — только аргументы самого
        // `rm`, до конца его подкоманды. Раньше просматривались все токены
        // цепочки, и `cd /Users/me/app && rm -rf .build` или
        // `ls /etc; rm -rf build` блокировались как удаление `/Users/me/app`
        // и `/etc`.
        for (index, token) in tokens.enumerated() where isRemovalTarget(at: index, in: tokens) {
            let value = cleanToken(token)
            // Исполняемый файл (`/bin/rm`, `/usr/bin/sudo`) — не цель удаления:
            // без этого F04-распознавание считало `/bin`/`/usr` системными
            // папками и блокировало безопасный `/bin/rm -rf ./build`.
            if isExecutableToken(at: index, in: tokens) { continue }
            // Owner 2026-12-13: внутри папки проекта жёсткого запрета нет.
            if isWithinProject(value, projectRoot: projectRoot, home: projectHome) { continue }
            if value == "/" || value == "/*" || value == "//" {
                return rootReason
            }
            if isHomePath(value) {
                return "Deleting the home directory is blocked (destructive command)."
            }
            if isSystemPath(value) {
                return "Deleting system directory \(value) is blocked (destructive command)."
            }
        }
        return nil
    }

    /// Токен в позиции исполняемого файла: начало команды, после
    /// `bash -c`/`-exec`, разделителя цепочки или обёртки
    /// (`sudo`, `eval`, …). Токены-цели после флагов сюда не попадают.
    /// Что: токены в исполнительной позиции не являются целями удаления.
    ///
    /// Вход: индекс токена и все токены команды.
    /// Выход: true, если токен — исполняемый файл, а не цель удаления.
    /// Зависимости: `commandBaseName`, `cleanToken`.
    private static func isExecutableToken(at index: Int, in tokens: [String]) -> Bool {
        if index == 0 { return true }
        let previous = cleanToken(tokens[index - 1])
        let separators: Set<String> = ["&&", "||", "|", "&", ";", "-c", "-exec", "-execdir", "-ok", "-okdir"]
        if separators.contains(previous) { return true }
        let wrappers: Set<String> = ["sudo", "doas", "env", "command", "exec", "builtin", "nohup", "eval", "xargs"]
        return wrappers.contains(commandBaseName(previous))
    }

    private static let rootReason = "Deleting the filesystem root is blocked (destructive command)."

    /// Разделители подкоманд среди токенов.
    private static let chainSeparators: Set<String> = ["&&", "||", "|", "&", ";"]

    /// Токен — аргумент команды `rm` (а не другой команды цепочки).
    ///
    /// - Input: индекс токена и все токены.
    /// - Output: true, если ближе к токену слева стоит `rm`, а не
    ///   разделитель подкоманд или `cd`.
    /// - What: T3 (ревью 2026-12-13) — ограничивает проверку целей удаления
    ///   аргументами `rm`.
    /// - Dependencies: `commandBaseName`, `chainSeparators`.
    private static func isRemovalTarget(at index: Int, in tokens: [String]) -> Bool {
        var cursor = index - 1
        while cursor >= 0 {
            let raw = tokens[cursor]
            if chainSeparators.contains(raw) { return false }
            let name = commandBaseName(cleanToken(raw))
            if name == "rm" { return true }
            if name == "cd" { return false }
            cursor -= 1
        }
        return false
    }

    /// Токен стоит на месте команды, а не аргумента.
    ///
    /// - Input: индекс токена и все токены.
    /// - Output: true в начале строки, после разделителя подкоманд или
    ///   после обёрток (`sudo -n`, `timeout 5`, `bash -c`, `xargs`).
    /// - What: T3 (ревью 2026-12-13) — `grep shutdown log.txt` и
    ///   `man reboot` блокировались как выключение машины.
    /// - Dependencies: `commandBaseName`, `cleanToken`, `chainSeparators`.
    private static func isCommandPosition(at index: Int, in tokens: [String]) -> Bool {
        let wrappers: Set<String> = [
            "sudo", "doas", "env", "command", "exec", "builtin", "nohup", "eval",
            "xargs", "timeout", "gtimeout", "nice", "time", "caffeinate", "arch",
            "stdbuf", "unbuffer", "bash", "sh", "zsh", "dash", "ksh",
        ]
        var cursor = index - 1
        while cursor >= 0 {
            let raw = tokens[cursor]
            if chainSeparators.contains(raw) { return true }
            let value = cleanToken(raw)
            if value.hasPrefix("-") || value.contains("=") || Int(value) != nil {
                cursor -= 1
                continue
            }
            return wrappers.contains(commandBaseName(value))
        }
        return true
    }

    /// Системные корни: удаление самого корня или любого пути внутри него
    /// необратимо ломает машину. `/tmp` и пользовательские временные папки
    /// сознательно не входят в список.
    private static let systemRoots = [
        "/users", "/system", "/library", "/applications", "/etc",
        "/usr", "/bin", "/sbin", "/opt", "/cores", "/volumes", "/home"
    ]

    /// Снимает обрамляющие кавычки и знаки командной строки, чтобы
    /// `rm -rf "/Users/x";` распознавался так же, как `rm -rf /Users/x`.
    ///
    /// Вход: токен. Выход: очищенный токен. Зависимости: нет.
    private static func cleanToken(_ token: String) -> String {
        token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{};,"))
    }

    /// Домашний каталог: `~`, `~/…`, `~user`, `$HOME`, `${HOME}/…`.
    ///
    /// Вход: токен. Выход: true, если путь ведёт в домашний каталог.
    /// Зависимости: нет.
    /// - Input: `value` — String
    /// - Output: Bool
    /// - What: Домашний каталог: `~`, `~/…`, `~user`, `$HOME`, `${HOME}/…`.
    /// - Dependencies: нет
    private static func isHomePath(_ value: String) -> Bool {
        if value.hasPrefix("~") { return true }
        if value == "$home" || value.hasPrefix("$home/") { return true }
        if value.hasPrefix("${home}") { return true }
        return false
    }

    /// Путь внутри системного корня. `/private/tmp` и
    /// `/private/var/folders` — временные каталоги, их удаление не ломает
    /// систему, поэтому они исключены.
    ///
    /// Вход: токен. Выход: true для системного пути. Зависимости: нет.
    /// - Input: `value` — String
    /// - Output: Bool
    /// - What: Путь внутри системного корня. `/private/tmp` и `/private/var/folders` — временные каталоги, их удаление не ломает систему, поэтому они исключены.
    /// - Dependencies: нет
    private static func isSystemPath(_ value: String) -> Bool {
        if value.hasPrefix("/private") {
            if value.hasPrefix("/private/tmp") || value.hasPrefix("/private/var/folders") {
                return false
            }
            return value == "/private" || value.hasPrefix("/private/")
        }
        for root in systemRoots {
            if value == root || value.hasPrefix(root + "/") { return true }
        }
        return false
    }

    /// - Input: executable name and argument slice of a normalized invocation.
    /// - Output: disk wipe reason or nil for inspection and status operations.
    /// - What: keep approval and hard-block classification consistent.
    /// - Dependencies: normalizedTokens, ShellCommandScanner.
    static func diskOperationReason(name: String, args: ArraySlice<String>) -> String? {
        if name == "mkfs" || name.hasPrefix("mkfs.") || name == "newfs" || name.hasPrefix("newfs_") {
            guard args.contains(where: { !$0.hasPrefix("-") }) else { return nil }
            return "Formatting a disk is blocked (destructive command)."
        }
        guard name == "diskutil" else { return nil }
        let verbs = args.lazy.filter { !$0.hasPrefix("-") }.prefix(2).map { $0.lowercased() }
        guard let action = verbs.first else { return nil }
        let erase = ["erasedisk", "erasevolume", "partitiondisk", "secureerase", "zerodisk",
                     "randomdisk", "reformat", "mergepartitions", "splitpartition",
                     "partition", "erase", "erasevol"]
        if erase.contains(action) || (["apfs", "corestorage", "cs", "appleraid"].contains(action)
            && verbs.dropFirst().first?.hasPrefix("delete") == true) {
            return "Erasing or repartitioning a disk is blocked (destructive command)."
        }
        return nil
    }

    /// Блокирует форматирование (mkfs/diskutil) и перезапись блочных устройств
    /// (dd … of=/dev/…).
    ///
    /// Вход: токены команды. Выход: причина или nil.
    /// Зависимости: нет.
    /// - Input: `tokens` — [String]
    /// - Output: String?
    /// - What: Блокирует форматирование (mkfs/diskutil) и перезапись блочных устройств (dd … of=/dev/…).
    /// - Dependencies: `Formatting`, `Erasing`, `Overwriting`
    private static func deviceWipeReason(_ tokens: [String]) -> String? {
        for (index, token) in tokens.enumerated() {
            if let reason = diskOperationReason(name: commandBaseName(token), args: tokens.dropFirst(index + 1)) {
                return reason
            }
        }
        if tokens.contains(where: { commandBaseName($0) == "dd" }),
           tokens.contains(where: { $0.hasPrefix("of=/dev/") }) {
            return "Overwriting a device is blocked (destructive command)."
        }
        return nil
    }

    /// Блокирует перезагрузку/выключение системы.
    ///
    /// Вход: токены команды. Выход: причина или nil.
    /// Зависимости: нет.
    /// - Input: `tokens` — [String]
    /// - Output: String?
    /// - What: Блокирует перезагрузку/выключение системы.
    /// - Dependencies: `System`
    private static func systemPowerReason(_ tokens: [String]) -> String? {
        let powerTokens = ["shutdown", "reboot", "halt", "poweroff"]
        if tokens.indices.contains(where: {
            powerTokens.contains(commandBaseName(tokens[$0])) && isCommandPosition(at: $0, in: tokens)
        }) {
            return "System reboot/shutdown is blocked (destructive command)."
        }
        return nil
    }

    /// - Input: один токен команды.
    /// - Output: имя исполняемого файла без каталога (`/bin/rm` → `rm`);
    ///   токены без имени (`/`, `dir/`) возвращаются как есть.
    /// - What: `/bin/rm -rf /` раньше проходил проверку, потому что искался
    ///   только голый токен `rm` (аудит 2026-12-11, F04).
    /// - Dependencies: нет.
    package static func commandBaseName(_ token: String) -> String {
        guard token.contains("/"), !token.hasSuffix("/"),
              let last = token.split(separator: "/").last else { return token }
        return String(last)
    }

    /// Блокирует fork-бомбы вида `:(){ :|:& };:`.
    ///
    /// Вход: исходная команда (в токенах паттерн разрушается). Выход: причина.
    /// Зависимости: нет.
    /// - Input: `command` — String
    /// - Output: String?
    /// - What: Блокирует fork-бомбы вида `:(){ :|:& };:`.
    /// - Dependencies: `Fork`
    private static func forkBombReason(_ command: String) -> String? {
        let lower = command.lowercased()
        if lower.contains(":(){") || lower.contains(":|:") {
            return "Fork bomb is blocked (destructive command)."
        }
        return nil
    }
}

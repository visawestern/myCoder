import Foundation

/// Правило владельца для git (2026-12-12), то же, что в его git-shim:
/// разрешено только то, что не теряет работу; всё теряющее и всё не
/// перечисленное — запрещено по умолчанию. Здесь «запрещено» значит
/// красную карточку подтверждения: владелец приложения может разрешить.
///
/// Разрешено без условий: add, commit, init; без подкоманды — только
/// --version/--help и подобные. Условно: push (fast-forward), archive,
/// fetch, reset --soft, read-only подкоманды и read-only формы branch,
/// tag, remote, config, stash, worktree, notes, submodule, symbolic-ref.
/// Глобальные опции (-C, -c, --git-dir, --work-tree, …) пропускаются так
/// же, как в shim; неизвестная глобальная опция — запрещена.
package enum GitShimPolicy {
    package static let alwaysAllowed: Set<String> = ["add", "commit", "init"]

    package static let readOnly: Set<String> = [
        "status", "log", "diff", "show", "blame", "ls-files", "ls-tree", "cat-file",
        "rev-parse", "describe", "shortlog", "grep", "reflog", "name-rev", "merge-base",
        "count-objects", "cherry", "range-diff", "rev-list", "diff-tree", "diff-index",
        "diff-files", "check-ignore", "show-branch", "ls-remote", "for-each-ref",
        "show-ref", "var", "check-ref-format", "whatchanged", "help",
    ]

    private static let longWithValue: Set<String> = [
        "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env",
    ]

    private static let longNoValue: Set<String> = [
        "--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs", "--icase-pathspecs",
        "--no-optional-locks", "--no-pager", "--paginate", "--no-replace-objects", "--bare",
        "--html-path", "--man-path", "--info-path", "--exec-path", "--version", "--help",
    ]

    /// - Input: аргументы git без слова `git`.
    /// - Output: причина для красной карточки или nil, если команда разрешена.
    /// - What: повторяет решение git-shim владельца для одной команды.
    /// - Dependencies: `findSubcommand`, хелперы форм ниже.
    package static func forbiddenReason(_ args: [String]) -> String? {
        switch findSubcommand(args) {
        case .blocked(let token):
            return reason(token)
        case .none:
            let harmless: Set<String> = ["--version", "--help", "-h", "-v", "--html-path",
                                         "--man-path", "--info-path", "--exec-path"]
            let ok = args.contains { harmless.contains($0) || $0.hasPrefix("--exec-path=") }
            return ok ? nil : reason("<none>")
        case .subcommand(let index, let sub):
            let rest = Array(args[(index + 1)...])
            return subcommandReason(sub, rest)
        }
    }

    /// - Input: подкоманда и её аргументы.
    /// - Output: причина или nil.
    /// - What: ветки shim по подкомандам.
    /// - Dependencies: хелперы форм.
    private static func subcommandReason(_ sub: String, _ rest: [String]) -> String? {
        switch sub {
        case "archive":
            return rest.first(where: isArchiveBlocked).map { reason("archive \($0)") }
        case "fetch":
            return rest.first(where: isFetchBlocked).map { reason("fetch \($0)") }
        case "reset":
            return isSoftResetAllowed(rest) ? nil : reason((["reset"] + rest).joined(separator: " "))
        case "push":
            return rest.first(where: isPushBlocked).map { reason("push \($0)") }
        default:
            break
        }
        if let allowed = mixedReadOnly(sub, rest) {
            return allowed ? nil : reason(([sub] + rest).joined(separator: " "))
        }
        if alwaysAllowed.contains(sub) { return nil }
        guard readOnly.contains(sub) else { return reason(sub) }
        if sub == "reflog", let bad = rest.first(where: { ["expire", "delete", "update"].contains($0) }) {
            return reason("reflog \(bad)")
        }
        if let bad = rest.first(where: isDangerousFlag) { return reason("\(sub) \(bad)") }
        return nil
    }

    /// - Input: подкоманда и аргументы. - Output: nil — не смешанная команда,
    ///   true — read-only форма, false — запись.
    /// - What: смешанные команды shim. - Dependencies: хелперы `is…ReadOnly`.
    private static func mixedReadOnly(_ sub: String, _ rest: [String]) -> Bool? {
        switch sub {
        case "branch": return isBranchReadOnly(rest)
        case "tag": return isTagReadOnly(rest)
        case "remote": return [nil, "show", "get-url"].contains(firstPositional(rest))
        case "config": return isConfigReadOnly(rest)
        case "stash":
            return ["list", "show"].contains(firstPositional(rest) ?? "") && !rest.contains(where: isDangerousFlag)
        case "worktree": return firstPositional(rest) == "list"
        case "notes": return ["list", "show"].contains(firstPositional(rest) ?? "")
        case "submodule": return firstPositional(rest) == "status"
        case "symbolic-ref": return isSymbolicRefReadOnly(rest)
        default: return nil
        }
    }

    /// - Input: запрещённая форма. - Output: текст причины.
    /// - What: одна фраза для карточки. - Dependencies: нет.
    package static func reason(_ what: String) -> String {
        "Owner git rule: `git \(what)` can lose work. Only add, commit, init, fast-forward push, "
            + "fetch, archive, reset --soft and read-only git commands run without confirmation."
    }

    // MARK: - Global options

    package enum Parsed: Equatable {
        case subcommand(Int, String)
        case none
        case blocked(String)
    }

    /// - Input: аргументы git. - Output: подкоманда, её отсутствие или запрет.
    /// - What: пропускает глобальные опции (-C, -c, --git-dir, …) как shim.
    /// - Dependencies: `longWithValue`, `longNoValue`.
    package static func findSubcommand(_ args: [String]) -> Parsed {
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { return .none }
            if arg.hasPrefix("--") {
                let name = String(arg.split(separator: "=", maxSplits: 1).first ?? "")
                if let reason = globalOptionRunsProgram(name, arg: arg, next: index + 1 < args.count ? args[index + 1] : nil) {
                    return .blocked(reason)
                }
                if longWithValue.contains(name) && !arg.contains("=") {
                    index += 2
                } else if longNoValue.contains(name) || longWithValue.contains(name)
                            || arg.hasPrefix("--exec-path=") {
                    index += 1
                } else {
                    return .blocked(name)
                }
                continue
            }
            if arg.hasPrefix("-") && arg.count > 1 {
                var consumesNext = false
                let cluster = Array(arg.dropFirst())
                for (position, char) in cluster.enumerated() {
                    if char == "C" || char == "c" {
                        consumesNext = position + 1 == cluster.count
                        if char == "c", consumesNext, index + 1 < args.count,
                           configKeyRunsProgram(args[index + 1]) {
                            return .blocked("-c \(args[index + 1])")
                        }
                        break
                    }
                    if !"pPhv".contains(char) { return .blocked(arg) }
                }
                index += consumesNext ? 2 : 1
                continue
            }
            return .subcommand(index, arg)
        }
        return .none
    }

    /// - Input: имя длинной глобальной опции, весь аргумент и следующий.
    /// - Output: текст для причины, если опция подменяет запускаемую программу.
    /// - What: T11 (ревью 2026-12-13): `--exec-path=<dir>` меняет каталог
    ///   git-программ, `--config-env=<key>=<env>` задаёт ключ конфига так же,
    ///   как `-c`.
    /// - Dependencies: `configKeyRunsProgram`.
    private static func globalOptionRunsProgram(_ name: String, arg: String, next: String?) -> String? {
        if name == "--exec-path", arg.contains("=") { return arg }
        guard name == "--config-env" else { return nil }
        let value = arg.contains("=")
            ? String(arg.split(separator: "=", maxSplits: 1).last ?? "")
            : (next ?? "")
        return configKeyRunsProgram(value) ? "--config-env \(value)" : nil
    }

    /// - Input: `key=value` из `-c` / `--config-env`.
    /// - Output: true, если ключ задаёт внешнюю программу или алиас.
    /// - What: T11 (ревью 2026-12-13): `git -c core.pager='sh -c …' log`
    ///   выглядел как read-only `log`, но запускает любую команду. Ключи
    ///   pager/editor/fsmonitor/sshCommand/hooksPath/askpass, алиасы, фильтры,
    ///   драйверы diff/merge, credential/gpg-хелперы — запуск программы.
    /// - Dependencies: нет.
    package static func configKeyRunsProgram(_ assignment: String) -> Bool {
        let key = String(assignment.split(separator: "=", maxSplits: 1).first ?? "").lowercased()
        let exact: Set<String> = [
            "core.pager", "core.editor", "core.fsmonitor", "core.sshcommand", "core.hookspath",
            "core.askpass", "core.gitproxy", "core.alternaterefscommand", "sequence.editor",
            "diff.external", "credential.helper", "gpg.program", "uploadpack.packobjectshook",
            "sendemail.smtpserver", "ssh.variant", "protocol.allow",
        ]
        if exact.contains(key) { return true }
        let prefixes = ["pager.", "alias.", "filter.", "credential.", "gpg.", "protocol.", "url.", "remote."]
        if prefixes.contains(where: key.hasPrefix) { return true }
        let suffixes = [".textconv", ".command", ".driver", ".program", ".helper",
                        ".receivepack", ".uploadpack", ".proxy", ".cmd", ".tool"]
        return suffixes.contains(where: key.hasSuffix)
    }

    // MARK: - Forms

    /// - Input: аргумент. - Output: true для --output/--ext-diff/--textconv/--open-files-in-pager.
    /// - What: флаги read-only команд, пишущие файлы или запускающие программы.
    /// - Dependencies: нет.
    package static func isDangerousFlag(_ arg: String) -> Bool {
        arg == "--output" || arg.hasPrefix("--output=") || arg == "--ext-diff" || arg == "--textconv"
            || arg == "--open-files-in-pager" || arg.hasPrefix("--open-files-in-pager=")
    }

    /// - Input: аргумент archive. - Output: true для --exec/--remote.
    /// - What: внешняя команда или чужой транспорт. - Dependencies: нет.
    private static func isArchiveBlocked(_ arg: String) -> Bool {
        arg == "--exec" || arg.hasPrefix("--exec=") || arg == "--remote" || arg.hasPrefix("--remote=")
    }

    /// - Input: аргумент fetch. - Output: true для запрещённых токенов.
    /// - What: --upload-pack/--exec, -u, --stdin, автоуборка, refspec-удаление.
    /// - Dependencies: нет.
    private static func isFetchBlocked(_ arg: String) -> Bool {
        let exact: Set<String> = ["--upload-pack", "--exec", "--update-head-ok", "-u", "--stdin",
                                  "--auto-gc", "--auto-maintenance"]
        let prefixes = ["--upload-pack=", "--exec=", "--auto-gc=", "--auto-maintenance=", ":", "+:"]
        return exact.contains(arg) || prefixes.contains { arg.hasPrefix($0) }
    }

    /// - Input: аргумент push. - Output: true для force/mirror/delete/prune/+/:/команд.
    /// - What: обычный fast-forward push разрешён. - Dependencies: нет.
    private static func isPushBlocked(_ arg: String) -> Bool {
        let exact: Set<String> = ["--delete", "--mirror", "--prune", "--prune-tags", "--receive-pack", "--exec"]
        if exact.contains(arg) || arg.hasPrefix("--receive-pack=") || arg.hasPrefix("--exec=")
            || arg.hasPrefix("--force") || arg.hasPrefix(":") || arg.hasPrefix("+") {
            return true
        }
        return arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.count > 1
            && (arg.contains("f") || arg.contains("d"))
    }

    /// - Input: аргументы reset. - Output: true только для --soft и ≤1 tree-ish.
    /// - What: --soft двигает лишь HEAD. - Dependencies: нет.
    package static func isSoftResetAllowed(_ rest: [String]) -> Bool {
        let modes = ["--hard", "--mixed", "--merge", "--keep"]
        let pathspec: Set<String> = ["--patch", "--pathspec-from-file", "--pathspec-file-nul",
                                     "--intent-to-add", "--recurse-submodules"]
        var hasSoft = false
        var positionals = 0
        for arg in rest {
            if arg == "--" { return false }
            if modes.contains(where: { arg == $0 || arg.hasPrefix($0 + "=") }) { return false }
            if pathspec.contains(arg) || arg.hasPrefix("--pathspec-from-file=")
                || arg.hasPrefix("--recurse-submodules=") {
                return false
            }
            if arg == "--soft" {
                hasSoft = true
                continue
            }
            if arg.hasPrefix("-") && arg.count > 1 {
                if !arg.hasPrefix("--") && (arg.contains("p") || arg.contains("N")) { return false }
                continue
            }
            positionals += 1
        }
        return hasSoft && positionals <= 1
    }

    /// - Input: аргументы. - Output: первый позиционный аргумент.
    /// - What: глагол смешанной команды. - Dependencies: нет.
    private static func firstPositional(_ rest: [String]) -> String? {
        rest.first { !$0.hasPrefix("-") }
    }

    /// - Input: аргументы branch. - Output: true для просмотра.
    /// - What: список, --list/-l, --format, --show-current. - Dependencies: нет.
    private static func isBranchReadOnly(_ rest: [String]) -> Bool {
        let writes: Set<String> = ["--create", "--delete", "--move", "--copy", "--set-upstream-to",
                                   "--unset-upstream", "--edit-description", "--force", "--track", "--no-track"]
        var positionals = 0
        var listMode = false
        for arg in rest {
            if writes.contains(arg) || arg.hasPrefix("--set-upstream-to=") { return false }
            if arg == "--list" || arg.hasPrefix("--format") {
                listMode = true
                continue
            }
            if arg.hasPrefix("-") && arg.count > 1 {
                if !arg.hasPrefix("--") {
                    if arg.dropFirst().contains(where: { "dDmMcCfu".contains($0) }) { return false }
                    if arg.contains("l") { listMode = true }
                }
                continue
            }
            positionals += 1
        }
        return listMode || positionals == 0
    }

    /// - Input: аргументы tag. - Output: true для просмотра/проверки.
    /// - What: создание, удаление и force запрещены. - Dependencies: нет.
    private static func isTagReadOnly(_ rest: [String]) -> Bool {
        let writes: Set<String> = ["--annotate", "--message", "--sign", "--local-user", "--force",
                                   "--delete", "--edit", "--file", "--create-reflog"]
        let reads: Set<String> = ["--list", "--contains", "--points-at", "--merged", "--no-merged",
                                  "--sort", "--column", "--no-column", "--verify"]
        var positionals = 0
        var readMode = false
        for arg in rest {
            if writes.contains(arg) || arg.hasPrefix("--cleanup") || arg.hasPrefix("--file=") { return false }
            if reads.contains(arg) || arg.hasPrefix("--format") {
                readMode = true
                continue
            }
            if arg.hasPrefix("-") && arg.count > 1 {
                if !arg.hasPrefix("--") {
                    if arg.dropFirst().contains(where: { "amsuefdF".contains($0) }) { return false }
                    if arg.contains("l") || arg.contains("v") { readMode = true }
                }
                continue
            }
            positionals += 1
        }
        return readMode || positionals == 0
    }

    /// - Input: аргументы config. - Output: true для чтения.
    /// - What: --get*/--list/-l и `config <key>`. - Dependencies: нет.
    private static func isConfigReadOnly(_ rest: [String]) -> Bool {
        var positionals = 0
        var skipNext = false
        for arg in rest {
            if skipNext {
                skipNext = false
                continue
            }
            if ["--file", "--blob", "--type", "--default"].contains(arg) {
                skipNext = true
                continue
            }
            if ["--add", "--replace-all", "--remove-section", "--rename-section", "--edit"].contains(arg)
                || arg.hasPrefix("--unset") {
                return false
            }
            if arg.hasPrefix("-") && arg.count > 1 {
                if !arg.hasPrefix("--") && arg.contains("e") { return false }
                if arg == "-f" { skipNext = true }
                continue
            }
            positionals += 1
        }
        return positionals <= (rest.contains("--get-urlmatch") ? 2 : 1)
    }

    /// - Input: аргументы symbolic-ref. - Output: true для чтения.
    /// - What: запись (-d или ref+target) запрещена. - Dependencies: нет.
    private static func isSymbolicRefReadOnly(_ rest: [String]) -> Bool {
        var positionals = 0
        for arg in rest {
            if arg == "-d" || arg == "--delete" || arg.hasPrefix("--delete=") { return false }
            if arg.hasPrefix("-") && arg.count > 1 {
                if !arg.hasPrefix("--") && arg.contains("d") { return false }
                continue
            }
            positionals += 1
        }
        return positionals <= 1
    }
}

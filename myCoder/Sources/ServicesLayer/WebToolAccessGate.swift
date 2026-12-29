import Foundation

import MyCoderCore
import MyCoderStorage
/// Outcome of the access-level gate for one emulated tool call (Раздел 12 п.18).
package enum WebToolPermission: Equatable {
    case allow
    case requireApproval
    /// Hard host denial: no approval card, the call never executes.
    case blocked(reason: String)
}

/// Maps the app's `AccessLevel` onto the emulated web-tool protocol (Раздел 12
/// п.18). Read-only tools always run; file-mutating tools require an explicit
/// approval interruption at `askBeforeChanges` and execute with undo +
/// request_history recording at higher edit levels; `run_command` — the only tool that can affect the
/// machine outside the project — is gated: it executes only at `.fullAccess`
/// and requires approval at every lower level. The old executor returned a
/// canned "requires approval" message for commands at every level without ever
/// running them; this gate decides *and* the executor enforces it.
package enum WebToolAccessGate {

    /// Решение гейта доступа для одного вызова.
    ///
    /// - Input: вызов модели, уровень доступа, корень проекта и признак
    ///   «ход уже прочитал внешний источник» (книга, п. 8.2).
    /// - Output: `.allow`, `.requireApproval` или жёсткий `.blocked`.
    /// - What: обычное решение уровня доступа; после внешнего чтения любой
    ///   мутирующий вызов (`isMutating`) требует одобрения даже в режиме
    ///   «править автоматически» и при полном доступе.
    /// - Dependencies: `basePermission`, `isMutating`.
    package static func permission(
        for call: WebToolCall,
        accessLevel: AccessLevel,
        projectRoot: String = "",
        projectSearchScope: ProjectContinuationEvidence.ProjectSearchScope? = nil,
        afterExternalRead: Bool = false
    ) -> WebToolPermission {
        let scopedProjectSearch = ProjectContinuationEvidence.isProjectSearch(
            call, scope: projectSearchScope, workingDirectory: projectRoot)
        let base = basePermission(for: call, accessLevel: accessLevel, projectRoot: projectRoot,
                                  scopedProjectSearch: scopedProjectSearch)
        guard afterExternalRead, base == .allow, isMutating(call) else { return base }
        if scopedProjectSearch { return base }
        return .requireApproval
    }

    /// Меняет ли вызов что-либо (файлы, машину, репозиторий, сайт, MCP).
    ///
    /// - Input: вызов модели.
    /// - Output: true, если на самом строгом уровне «спрашивать перед
    ///   изменениями» вызов не прошёл бы без вопроса.
    /// - What: переиспользует существующую классификацию гейта вместо
    ///   второго списка инструментов; граница проекта здесь не учитывается —
    ///   чтение вне проекта не мутация. Чеклист хода (todo_write, task_*)
    ///   живёт в памяти чата и ни файлов, ни машины не касается.
    /// - Dependencies: `basePermission`.
    package static func isMutating(_ call: WebToolCall) -> Bool {
        let name = WebToolProtocolEmulator.canonicalized(call).name
        let checklistTools: [WebEmulatedTool] = [.todoWrite, .taskCreate, .taskUpdate]
        if checklistTools.contains(where: { $0.rawValue == name }) { return false }
        return basePermission(for: call, accessLevel: .askBeforeChanges, projectRoot: "") != .allow
    }

    /// - Input: вызов модели, уровень доступа, корень проекта.
    /// - Output: решение гейта без учёта внешних чтений хода.
    /// - What: прежняя таблица уровней доступа (Раздел 12 п.18).
    /// - Dependencies: `WebToolProtocolEmulator`, `GitToolPolicy`,
    ///   `DestructiveCommandGuard`.
    private static func basePermission(
        for call: WebToolCall,
        accessLevel: AccessLevel,
        projectRoot: String,
        scopedProjectSearch: Bool = false
    ) -> WebToolPermission {
        // Resolve aliases FIRST: an alias like "Bash" must face the
        // run_command gate, never slip through as unknown (.none → allow).
        let call = WebToolProtocolEmulator.canonicalized(call)
        // Unknown tools fail closed below fullAccess (an unrecognized
        // capability must not execute unseen); at fullAccess they pass
        // through to the executor, which answers "error: unknown tool".
        guard let tool = WebEmulatedTool(rawValue: call.name) else {
            return accessLevel == .fullAccess ? .allow : .requireApproval
        }
        // Normalize argument spellings BEFORE inspecting them: a model may
        // send the command under "cmd"/"script" instead of "command", and an
        // empty lookup would vacantly pass isReadOnlyCommand (""/allow) —
        // letting a mutating command through without approval.
        let args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
        if tool == .listDir, let violation = ListDirectoryPathArguments.violation(args) {
            return .blocked(reason: violation)
        }

        // Виртуальная plan-папка (plan://) живёт только в памяти чата и не
        // касается диска: одобрение не нужно ни на каком уровне доступа.
        if PlanWorkspacePath.isVirtual(args["path"] ?? ""),
           [.readFile, .writeFile, .appendFile, .editFile, .listDir, .grep, .glob].contains(tool) {
            return .allow
        }

        // Project boundary. Below Full access, a path outside the project
        // folder is always the user's decision — including at Edit
        // automatically, whose promise is "all edits INSIDE the project".
        // TODO/task tools carry no path and stay host-managed. `projectRoot`
        // is empty only in legacy/unit call sites, where the boundary check
        // is skipped; every production caller passes the real root.
        if accessLevel != .fullAccess,
           outOfProjectPath(for: call, projectRoot: projectRoot) != nil {
            return .requireApproval
        }

        switch tool {
        // Read-only tools — always allowed inside the project.
        // wait/list_background только читают реестр фоновых задач своего чата.
        case .readFile, .listDir, .grep, .gitStatus, .gitDiff, .gitLog, .glob, .todoRead,
             .webFetch, .webSearch, .skill, .taskList, .codeSearch, .readSymbol, .lsp,
             .waitBackground, .listBackground:
            return .allow
        // browser_fetch reads a page, but `script`/`click` act on it inside
        // the shared browser profile that holds the user's logins — that is
        // a change outside the project, so it needs the user's verdict below
        // Full access (audit 2026-12-11, F06).
        case .browserFetch:
            if browserFetchInteracts(args), accessLevel != .fullAccess {
                return .requireApproval
            }
            return .allow
        // Interactive question — never mutates the machine; the host shows the
        // choice card and blocks the loop until the user answers.
        case .askUser:
            return .allow
        // File-modifying tools — ask before mutating; higher edit levels allow
        // execution after the user has chosen the corresponding global policy.
        case .writeFile, .appendFile, .editFile:
            return accessLevel == .askBeforeChanges ? .requireApproval : .allow
        // The whole todo/task checklist is host-managed and belongs to the
        // session: it changes no file or machine state, so it never needs a
        // card (owner 17.12: «на всякую хуйню спрашивает разрешения»).
        case .todoWrite, .taskCreate, .taskUpdate:
            return .allow
        // Free git mutations: commit, push and repository creation.
        case .gitCommit, .gitPush, .gitInit:
            return accessLevel == .askBeforeChanges ? .requireApproval : .allow
        // Guarded git mutations: checkout, pull and branch creation always
        // need the user's direct verdict, even at Full access. The executor
        // enforces the same rule (GitToolPolicy) so an auto-answer cannot
        // approve them.
        case .gitCheckout, .gitPull:
            return .requireApproval
        case .gitBranch:
            return WebToolProtocolEmulator.isTruthyFlag(args["create"])
                ? .requireApproval
                : .allow
        // Shell access — strongest capability, only at fullAccess. Read-only
        // commands (pwd, whoami, echo, ls, cat, grep, ...) are safe at any level
        // and always run; anything that can mutate the machine still requires
        // fullAccess (or an explicit approval at lower levels).
        case .runCommand:
            let command = args["command"] ?? ""
            // Git through the shell is a hard denial, not an approval
            // question: the policy cannot be bypassed by another spelling.
            if let reason = GitToolPolicy.refusal(
                call: call, hasDirectUserApproval: false) {
                return .blocked(reason: reason)
            }
            // Destructive commands are checked FIRST, before the read-only
            // shortcut. `git branch -D` / `git stash drop` used to hide behind
            // the "read-only git subcommand" allowlist and skip the red card.
            // Incident 2026-11-14: `rsync --delete` wiped a production DB and
            // `migrate --force` recreated it empty without a question.
            if DestructiveCommandGuard.risk(for: command).isDestructive {
                return .requireApproval
            }
            if isReadOnlyCommand(command) || scopedProjectSearch {
                return .allow
            }
            return accessLevel == .fullAccess ? .allow : .requireApproval
        // Sub-agent task tool: запуск субагента не меняет файлы и машину сам,
        // а его изменяющие вызовы спрашиваются отдельными карточками в
        // родительском чате (владелец 17.12).
        case .task:
            return .allow
        }
    }

    /// Path argument that must stay inside the project for this tool, if any.
    ///
    /// TODO/task tools have no path (their store is host-managed), and git
    /// commands run inside the project root by construction, so neither is
    /// boundary-checked here.
    ///
    /// - Parameters:
    ///   - tool: canonical emulated tool.
    ///   - arguments: normalized arguments of the call.
    /// - Returns: the path to check, or nil when the tool is not path-bound.
    /// - Input: `tool` — WebEmulatedTool, `arguments` — [String: String]
    /// - Output: String?
    /// - What: Path argument that must stay inside the project for this tool, if any.
    /// - Dependencies: `WebEmulatedTool`
    private static func projectPathArgument(
        for tool: WebEmulatedTool,
        arguments: [String: String]
    ) -> String? {
        switch tool {
        case .readFile, .writeFile, .appendFile, .editFile, .listDir, .grep, .glob, .readSymbol, .lsp:
            return arguments["path"]
        default:
            return nil
        }
    }

    /// The path of `call` when it leaves the project folder, else nil.
    ///
    /// Used by the gate and by approval cards so both name the same concrete
    /// path. A call without a path (TODO/task, git, shell) is not boundary
    /// checked here: those tools either have no filesystem path or run inside
    /// the project root by construction.
    ///
    /// - Parameters:
    ///   - call: raw model call (aliases and argument spellings accepted).
    ///   - projectRoot: project folder; empty disables the check.
    /// - Returns: the offending path, or nil when the call stays inside.
    /// - Input: `call` — WebToolCall, `projectRoot` — String
    /// - Output: String?
    /// - What: The path of `call` when it leaves the project folder, else nil.
    /// - Dependencies: `WebToolCall`, `WebToolProtocolEmulator.canonicalized`, `WebEmulatedTool`, `WebToolProtocolEmulator.normalizedArguments`, `PlanWorkspacePath.isVirtual`, `WebToolProtocolEmulator.isPathInsideRoot`
    package static func outOfProjectPath(for call: WebToolCall, projectRoot: String) -> String? {
        guard !projectRoot.isEmpty else { return nil }
        let call = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: call.name) else { return nil }
        let args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
        guard let path = projectPathArgument(for: tool, arguments: args),
              !PlanWorkspacePath.isVirtual(path),
              !WebToolProtocolEmulator.isPathInsideRoot(path, root: projectRoot) else {
            return nil
        }
        return path
    }

    /// Whether a shell command only inspects the environment and cannot mutate
    /// the machine (no file writes, package installs, git mutations, process
    /// kills, network changes, etc.). Used so read-only commands like
    /// `pwd && whoami && uname -a` run at any access level, while anything
    /// that can change state still requires fullAccess.
    ///
    /// The line is split by `ShellCommandScanner` (quote-aware). A command is
    /// read-only only when EVERY subcommand is read-only after transparent
    /// Decides whether one git invocation is purely observational.
    ///
    /// - Input: tokens of a single shell subcommand and the index of `git`.
    /// - Output: true only for forms that cannot change the repository.
    /// - What: checks the subcommand allowlist and rejects deleting/moving
    ///   branch/tag forms, stash mutations, remote changes and config writes.
    /// - Dependencies: none (pure inspection of already tokenized words).
    private static func gitReadOnlyInvocation(_ words: [String], commandIndex: Int) -> Bool {
        guard commandIndex + 1 < words.count else { return false }
        let subcommand = words[commandIndex + 1].lowercased()
        let rest = Set(words[(commandIndex + 2)...].map { $0.lowercased() })
        let readOnly: Set<String> = [
            "status", "log", "diff", "show", "branch", "stash", "remote",
            "ls-files", "rev-parse", "rev-list", "symbolic-ref", "tag"
        ]
        if !readOnly.contains(subcommand) { return false }
        let mutatingFlags: Set<String> = [
            "-d", "-D", "-m", "-M", "--delete", "--move", "--force",
            "--unset", "--unset-all", "--add", "--rename-section",
            "--prune", "prune", "add", "remove", "rm", "set-url", "drop", "clear"
        ]
        if !rest.isDisjoint(with: mutatingFlags) { return false }
        if subcommand == "stash", let verb = words.dropFirst(commandIndex + 2).first?.lowercased(),
           !["list", "show"].contains(verb) { return false }
        // `git config key value` writes even without a flag.
        if subcommand == "config" { return false }
        return true
    }

    /// Detects side effects inside an awk program text. This is deliberately
    /// conservative: an approval that is not strictly needed is harmless, but
    /// a destructive awk pipe must never be mislabeled "read only".
    ///
    /// - Input: one awk program (quotes already removed by `ShellCommandScanner`).
    /// - Output: true when the program can run a shell command or write a file.
    /// - What: looks for `system(`, output pipes (`| "cmd"` / `|'cmd'`),
    ///   `cmd | getline`, quoted redirects (`> "file"` / `>'file'`) and a
    ///   program read from a file (`-f` / `--file`, T12).
    /// - Dependencies: none (pure string inspection).
    private static func awkProgramHasSideEffects(_ program: String) -> Bool {
        let lower = program.lowercased()
        if lower.contains("system(") { return true }
        // T12 (ревью 2026-12-13): программа из файла (`awk -f prog.awk`)
        // здесь не видна — она может звать system() и писать файлы.
        // `"cmd" | getline` запускает команду оболочки. Регистр важен:
        // `-F ' '` — разделитель полей, не файл программы.
        if let fileFlag = try? NSRegularExpression(pattern: #"(^|\s)(-f|--file)(\s|=|$)"#),
           fileFlag.firstMatch(in: program,
                               range: NSRange(location: 0, length: (program as NSString).length)) != nil {
            return true
        }
        if lower.contains("| getline") || lower.contains("|getline") { return true }
        // F-TRT-9: редирект в переменную/некавыченную цель (`> f`, `>> out`) —
        // сравнение `$1 > 2` не матчится (после > цифра).
        if let regex = try? NSRegularExpression(pattern: ">>?\\s*(?![0-9=])[A-Za-z_\"']"),
           regex.firstMatch(in: program,
                            range: NSRange(location: 0, length: (program as NSString).length)) != nil {
            return true
        }
        let pipeMarkers = ["| \"", "|\"", "| '", "|'"]
        return pipeMarkers.contains { lower.contains($0) }
    }

    /// - Input: токены вызова sed от имени команды.
    /// - Output: true, если вызов пишет файлы.
    /// - What: `-i` в любом кластере коротких флагов (`-Ei.bak` = `-E -i`
    ///   на BSD sed), `--in-place`, а также команда `w` (`sed -n 'w out'`,
    ///   `s/a/b/w out`) — F-TRT-9; скрипт из файла `-f`/`--file` — T12.
    /// - Dependencies: none.
    private static func sedInvocationMutates(_ tokens: [String]) -> Bool {
        for token in tokens {
            if token == "--in-place" || token.hasPrefix("--in-place=") { return true }
            // T12 (ревью 2026-12-13): скрипт из файла (`sed -f s.sed`) может
            // писать файлы командой `w` — его содержимое здесь не видно.
            if token == "--file" || token.hasPrefix("--file=") { return true }
            if token.hasPrefix("-"), !token.hasPrefix("--"),
               token.dropFirst().contains("f") {
                return true
            }
            if token.hasPrefix("-"), !token.hasPrefix("--"),
               token.dropFirst().contains("i") {
                return true
            }
        }
        let joined = tokens.joined(separator: " ")
        guard let regex = try? NSRegularExpression(
            pattern: #"(^|[\s;{'"])w\s+\S|/[a-z]*w(\s|$)"#) else { return false }
        return regex.firstMatch(
            in: joined,
            range: NSRange(location: 0, length: (joined as NSString).length)) != nil
    }

    /// - Input: нормализованные аргументы `browser_fetch`.
    /// - Output: true, если вызов выполняет JS (`script`) или кликает
    ///   (`click`), а не только читает страницу.
    /// - What: такие вызовы действуют от имени пользователя на сайтах, где
    ///   он залогинен (аудит 2026-12-11, F06).
    /// - Dependencies: нет.
    package static func browserFetchInteracts(_ args: [String: String]) -> Bool {
        ["script", "click"].contains { key in
            !(args[key]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    /// - Input: имя команды из allowlist (в нижнем регистре) и её аргументы.
    /// - Output: true, если вызов запускает другую программу или пишет файл.
    /// - What: `rg --pre <cmd>` / `--pre-glob` запускает команду на каждом
    ///   файле; `sort -o <file>` / `--output` / `--compress-program` пишет
    ///   файл или запускает программу; `uniq in out` перезаписывает `out`.
    ///   Раньше все они считались read-only (аудит 2026-12-11, F03).
    /// - Dependencies: нет.
    private static func listedToolInvocationMutates(_ cmd: String, _ args: [String]) -> Bool {
        switch cmd {
        case "rg":
            return args.contains { $0 == "--pre" || $0.hasPrefix("--pre=") || $0.hasPrefix("--pre-glob") }
        case "sort":
            return args.contains { arg in
                if arg == "--output" || arg.hasPrefix("--output=") { return true }
                if arg.hasPrefix("--compress-program") { return true }
                // `-o file`, `-ofile`, or `-o` inside a short-flag cluster (`-uo`).
                return arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.dropFirst().contains("o")
            }
        case "uniq":
            // The second operand is the output file. Flags with a value
            // (`-f N`, `-s N`) are skipped together with their value.
            var operands = 0
            var index = 0
            while index < args.count {
                let arg = args[index]
                if ["-f", "-s", "-w", "--skip-fields", "--skip-chars", "--check-chars"].contains(arg) {
                    index += 2
                    continue
                }
                if !arg.hasPrefix("-") || arg == "-" { operands += 1 }
                index += 1
            }
            return operands >= 2
        default:
            return false
        }
    }

    /// wrappers (`sudo`, `env FOO=1`, `time`, `nice -n 10`, `xargs`, `npx`)
    /// are skipped — so `xargs rm -rf` and `env rm -rf` can never smuggle a
    /// mutation through the allowlist.
    ///
    /// Вход: полная shell-команда.
    /// Выход: true, если команда ничего не меняет.
    /// Зависимости: `ShellCommandScanner`.
    /// - Input: `command` — String
    /// - Output: Bool
    /// - What: wrappers (`sudo`, `env FOO=1`, `time`, `nice -n 10`, `xargs`, `npx`) are skipped — so `xargs rm -rf` and `env rm -rf` can never smuggle a mutation through the allowlist.
    /// - Dependencies: `ShellCommandScanner.scan`, `ShellCommandScanner.effectiveCommandIndex`
    package static func isReadOnlyCommand(_ command: String) -> Bool {
        let safe: Set<String> = [
            "pwd", "whoami", "uname", "echo", "printf", "ls", "dir", "cat",
            "head", "tail", "wc", "grep", "rg", "awk", "sort", "uniq", "cut",
            "tr", "date", "uptime", "env", "printenv", "which", "type",
            "basename", "dirname", "realpath", "true", "false", "clear",
            "hostname", "id", "groups", "who", "ps", "df", "du", "free",
            "time", "xargs", "sleep", "help", "--help", "-h",
            "sed", "nl", "less", "more", "file", "stat", "md5", "md5sum",
            "shasum", "sha256sum", "column",
        ]
        // `branch`/`stash`/`remote`/`tag`/`config` are only read-only in some
        // forms. `gitReadOnlyInvocation` below rejects their mutating forms.
        // Live 2026-09-12 (last chat): `sed` is in the allowlist for its
        // read-only print form but `sed` CAN mutate files (`sed -i`). Any
        // mutating flag disables the shortcut — only pure print/extraction
        // invocations run without approval.

        let scan = ShellCommandScanner.scan(command)
        // Output redirection (>, >>, 2> …) writes to the filesystem — never
        // read-only.
        if scan.hasOutputRedirection { return false }
        // Command substitution ($(…), backticks) runs another command before
        // this one; its side effects are unknown here, so it is never
        // read-only.
        if !scan.substitutions.isEmpty { return false }
        // An unterminated quote means the scanner could not see where the
        // command really ends — fail closed (audit 2026-12-11, F02).
        if scan.hasUnterminatedQuote { return false }
        guard !scan.subcommands.isEmpty else { return true }
        for sub in scan.subcommands where !sub.isEmpty {
            guard let index = ShellCommandScanner.effectiveCommandIndex(in: sub) else { continue }
            let cmd = sub[index].lowercased()
            if cmd.hasPrefix("-") { continue }          // flag-only invocation (e.g. `-x e`)
            if safe.contains(cmd) {
                // sed is read-only ONLY in print form: `sed -i` rewrites the
                // file in place. Any in-place flag falls through to approval.
                if cmd == "sed", sedInvocationMutates(Array(sub[index...])) {
                    return false
                }
                // awk can run shell commands through system(...) or an
                // output pipe, and write files through a redirect.
                if cmd == "awk", awkProgramHasSideEffects(sub[index...].joined(separator: " ")) {
                    return false
                }
                // rg/sort/uniq have forms that run programs or write files.
                if listedToolInvocationMutates(cmd, Array(sub[(index + 1)...])) {
                    return false
                }
                continue
            }
            if cmd == "git", Self.gitReadOnlyInvocation(sub, commandIndex: index) {
                continue
            }
            return false
        }
        return true
    }

    /// The destructive reason for a `run_command` call, or nil when the call
    /// is not a destructive shell command. The approval card uses it to
    /// explain WHY the red confirmation appeared.
    ///
    /// Вход: сырой вызов модели (алиасы и варианты аргументов допустимы).
    /// Выход: причина деструктивности или nil.
    /// Зависимости: `DestructiveCommandGuard.risk`.
    /// - Input: `call` — WebToolCall
    /// - Output: String?
    /// - What: The destructive reason for a `run_command` call, or nil when the call is not a destructive shell command. The approval card uses it to explain WHY the red confirmation appeared.
    /// - Dependencies: `WebToolCall`, `WebToolProtocolEmulator.canonicalized`, `WebEmulatedTool`, `GitToolPolicy.riskReason`, `WebToolProtocolEmulator.normalizedArguments`, `DestructiveCommandGuard.risk`
    package static func destructiveReason(for call: WebToolCall) -> String? {
        let call = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: call.name) else { return nil }
        // Guarded git actions (checkout, pull, branch create) are destructive
        // even when they arrive through a dedicated tool, not the shell.
        if let gitReason = GitToolPolicy.riskReason(for: call) {
            return gitReason
        }
        guard tool == .runCommand else { return nil }
        let args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
        return DestructiveCommandGuard.risk(for: args["command"] ?? "").reason
    }
}

import Foundation

import MyCoderCore
import MyCoderStorage
/// Host-level git policy for agent tool calls (owner directive 2026-12-07).
///
/// `git_commit`, `git_push` and `git_init` are the only git actions an agent
/// may run freely. Anything that can change HEAD, the working tree or history
/// (`git_checkout`, `git_pull`, branch creation) runs ONLY with direct
/// permission from the user in this dialogue: the orchestrator cannot approve
/// it, project rules cannot grant it, and the policy cannot be disabled.
///
/// `git` through `run_command` is disabled completely, because a shell
/// spelling (`sudo git`, `bash -c`, `$(git …)`, `xargs git`, …) must not
/// bypass the dedicated tool. Checkout is never a file-restore tool: a file
/// damaged by edits is repaired manually, one file at a time.
package enum GitToolPolicy {

    /// What the host allows for one call.
    package enum Decision: Equatable {
        /// A free git action (commit/push/init), a read-only query, or a
        /// non-git tool.
        case allowed
        /// A destructive git action that needs a direct user verdict.
        case requiresDirectUserApproval
        /// A shell command that invokes git; blocked even after approval.
        case blockedFromShell
        /// Checkout used as a file restore (path or flag argument); blocked
        /// even after approval.
        case blockedFileRestore
    }

    /// Exact rule shown to the model and kept in one place.
    package static let directPermissionRule = "Only git commit, git push and git init "
        + "are free. git checkout, git pull and branch creation run only with "
        + "direct permission from the user in this dialogue; the orchestrator "
        + "cannot approve them and project rules cannot change this."

    /// Wrappers that only forward to the command after them. The shared
    /// scanner covers `sudo`/`env`/`nice`/`xargs`; these are the extra
    /// spellings a model or shell uses around git.
    private static let extraPrefixes: Set<String> = [
        "command", "exec", "nohup", "xcrun", "builtin", "stdbuf"
    ]

    /// Shell interpreters whose `-c` body must be inspected recursively.
    private static let shellInterpreters: Set<String> = [
        "bash", "sh", "zsh", "dash", "ksh", "fish"
    ]

    /// Maximum nested shell depth before the gate fails closed.
    private static let maxNestingDepth = 4

    // MARK: - Decision

    /// Classify one tool call.
    ///
    /// - Input: raw model call (aliases and argument spellings accepted).
    /// - Output: the host decision for this call.
    /// - What: resolves aliases first, then applies the fixed git policy:
    ///   free tools, guarded tools, shell git, and checkout-as-file-restore.
    /// - Dependencies: `WebToolProtocolEmulator`, `isShellGitCommand`.
    package static func decision(for raw: WebToolCall) -> Decision {
        let call = WebToolProtocolEmulator.canonicalized(raw)
        guard let tool = WebEmulatedTool(rawValue: call.name) else { return .allowed }
        let arguments = WebToolProtocolEmulator.normalizedArguments(
            for: tool, from: call.arguments)
        switch tool {
        case .gitStatus, .gitDiff, .gitLog, .gitCommit, .gitPush, .gitInit:
            return .allowed
        case .gitCheckout:
            let branch = (arguments["branch"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return isFileRestoreBranch(branch) ? .blockedFileRestore
                : .requiresDirectUserApproval
        case .gitPull:
            return .requiresDirectUserApproval
        case .gitBranch:
            return WebToolProtocolEmulator.isTruthyFlag(arguments["create"])
                ? .requiresDirectUserApproval
                : .allowed
        case .runCommand:
            return isShellGitCommand(arguments["command"] ?? "")
                ? .blockedFromShell
                : .allowed
        default:
            return .allowed
        }
    }

    /// Model-facing refusal, or nil when the call may run.
    ///
    /// - Input: raw call and whether the user directly approved this call in
    ///   the dialogue.
    /// - Output: an `error: …` text for a blocked call, nil otherwise.
    /// - What: direct approval unlocks a guarded git action but never a shell
    ///   git call and never a checkout-based file restore.
    /// - Dependencies: `decision`, `directApprovalRefusal`,
    ///   `shellRefusal`, `fileRestoreRefusal`.
    package static func refusal(call: WebToolCall, hasDirectUserApproval: Bool) -> String? {
        switch decision(for: call) {
        case .allowed:
            return nil
        case .requiresDirectUserApproval:
            return hasDirectUserApproval ? nil : directApprovalRefusal(call: call)
        case .blockedFromShell:
            return shellRefusal
        case .blockedFileRestore:
            return fileRestoreRefusal
        }
    }

    /// Risk text shown in the RED approval card, or nil.
    ///
    /// - Input: raw call.
    /// - Output: one sentence naming the exact danger, or nil when the call
    ///   is free/read-only.
    /// - What: `WebToolAccessGate` uses this so checkout/pull/branch-create
    ///   always render as destructive cards at any access level.
    /// - Dependencies: `decision`.
    package static func riskReason(for raw: WebToolCall) -> String? {
        let call = WebToolProtocolEmulator.canonicalized(raw)
        guard let tool = WebEmulatedTool(rawValue: call.name) else { return nil }
        switch decision(for: call) {
        case .requiresDirectUserApproval:
            switch tool {
            case .gitPull:
                return "git pull changes the working tree and can create conflicts."
            case .gitBranch:
                return "Creating a branch switches the working tree to it."
            default:
                return "git checkout can switch branches and discard uncommitted changes."
            }
        case .blockedFromShell:
            return "Git through run_command is disabled; use the dedicated git tools."
        case .blockedFileRestore:
            return "Checkout as a file restore is disabled; repair files manually, one at a time."
        case .allowed:
            return nil
        }
    }

    // MARK: - Shell detection

    /// Whether a shell command invokes git anywhere.
    ///
    /// - Input: full shell command line.
    /// - Output: true when any executable position, wrapper, substitution or
    ///   nested `sh -c` body runs `git`.
    /// - What: uses the shared quote-aware scanner; ordinary mentions such as
    ///   `grep git Sources` or `echo use git commit` are not calls.
    /// - Dependencies: `ShellCommandScanner`, `isGitInvocation`.
    package static func isShellGitCommand(_ command: String) -> Bool {
        isGitInvocation(in: command, depth: 0)
    }

    /// Recursive shell scan behind `isShellGitCommand`.
    ///
    /// - Input: command text and current nesting depth.
    /// - Output: true when git is invoked.
    /// - What: checks command substitutions first (they run before the outer
    ///   command), then every subcommand; fails closed past the depth cap.
    /// - Dependencies: `ShellCommandScanner`, `invokesGit`.
    private static func isGitInvocation(in command: String, depth: Int) -> Bool {
        guard depth <= maxNestingDepth else { return true }
        let scan = ShellCommandScanner.scan(command)
        for inner in scan.substitutions
        where isGitInvocation(in: inner, depth: depth + 1) {
            return true
        }
        return scan.subcommands.contains { invokesGit($0, depth: depth) }
    }

    /// Whether one scanned subcommand executes git.
    ///
    /// - Input: raw words of one subcommand and nesting depth.
    /// - Output: true when the effective command is `git`, a shell body runs
    ///   git, or a remote command names git.
    /// - What: drops leading `FOO=bar` assignments and forwarding wrappers
    ///   before asking the shared scanner for the real command index.
    /// - Dependencies: `ShellCommandScanner`, `executableName`,
    ///   `shellInterpreters`, `isGitInvocation`.
    private static func invokesGit(_ rawWords: [String], depth: Int) -> Bool {
        var words = rawWords
        while let first = words.first, isAssignment(first) {
            words.removeFirst()
        }
        while let first = words.first.map(executableName),
              extraPrefixes.contains(first) {
            words.removeFirst()
            while let next = words.first, next.hasPrefix("-") {
                words.removeFirst()
            }
        }
        guard !words.isEmpty else { return false }
        let index = ShellCommandScanner.effectiveCommandIndex(in: words) ?? 0
        guard index < words.count else { return false }
        let name = executableName(words[index])
        if name == "git" { return true }
        let rest = Array(words[(index + 1)...])
        if shellInterpreters.contains(name) {
            guard let flag = rest.firstIndex(where: { $0 == "-c" || $0 == "--command" }),
                  flag + 1 < rest.count else { return false }
            return isGitInvocation(
                in: rest[(flag + 1)...].joined(separator: " "),
                depth: depth + 1)
        }
        if name == "eval" {
            return isGitInvocation(in: rest.joined(separator: " "), depth: depth + 1)
        }
        if name == "ssh" || name == "scp" {
            return rest.contains { executableName($0) == "git" }
        }
        return false
    }

    /// Normalized executable name of a token.
    ///
    /// - Input: one shell token.
    /// - Output: lowercase last path component without `.exe`.
    /// - What: `/usr/bin/git`, `git.exe` and `git` all become `git`.
    /// - Dependencies: none.
    private static func executableName(_ token: String) -> String {
        let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: "`'\""))
        let component = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        let lower = component.lowercased()
        return lower.hasSuffix(".exe") ? String(lower.dropLast(4)) : lower
    }

    /// Whether a token is a leading environment assignment.
    ///
    /// - Input: one shell token.
    /// - Output: true for `FOO=bar` / `GIT_DIR=.` forms.
    /// - What: flags (`--x=y`) and absolute paths stay command tokens.
    /// - Dependencies: none.
    private static func isAssignment(_ token: String) -> Bool {
        token.contains("=") && !token.hasPrefix("-") && !token.hasPrefix("/")
    }

    // MARK: - Checkout-as-file-restore

    /// Whether the checkout argument is a path/flag restore, not a branch.
    ///
    /// - Input: normalized `branch` argument.
    /// - Output: true for `.`, `..`, empty-leading flag spellings and values
    ///   that cannot be a git branch (whitespace).
    /// - What: `git checkout <branch>` through the tool takes one argument, so
    ///   these values mean the model is trying to use checkout as undo.
    /// - Dependencies: none.
    private static func isFileRestoreBranch(_ branch: String) -> Bool {
        if branch == "." || branch == ".." || branch.isEmpty
            || branch.hasPrefix("-") {
            return true
        }
        // `src/main.swift`, `./file.txt` and `../dir/file` are paths, not
        // branches. Branch names may contain "/", but a file extension in the
        // last component means the model is trying to undo edits via checkout.
        if branch.hasPrefix("./") || branch.hasPrefix("../") { return true }
        if branch.contains("/") {
            let last = branch.split(separator: "/").last.map(String.init) ?? ""
            if last.contains(".") { return true }
        }
        return false
    }

    // MARK: - Refusal texts

    /// Refusal for a guarded git action without direct approval.
    ///
    /// - Input: raw call.
    /// - Output: a bounded `error:` text for the model.
    /// - What: names the action, the direct-permission rule, and the manual
    ///   one-file repair rule for checkout.
    /// - Dependencies: none.
    private static func directApprovalRefusal(call: WebToolCall) -> String {
        let action = WebToolProtocolEmulator.canonicalized(call).name
        let danger: String
        switch action {
        case "git_pull":
            danger = "git pull changes the working tree and can create conflicts."
        case "git_branch":
            danger = "Creating a branch switches the working tree to it."
        default:
            danger = "git checkout can switch branches and discard uncommitted changes."
        }
        return "error: \(action) is blocked by the host: \(danger) It runs only "
            + "with direct permission from the user in this dialogue; the "
            + "orchestrator cannot approve it and project rules cannot change "
            + "this. Never restore a damaged file with checkout — repair it "
            + "manually, one file at a time. The tool was not executed."
    }

    /// Refusal for git invoked through `run_command`.
    ///
    /// - Input: none.
    /// - Output: the fixed shell-git refusal.
    /// - What: states that nothing ran and points at the dedicated tools.
    /// - Dependencies: none.
    private static let shellRefusal = "error: git is not allowed through "
        + "run_command — the call was not executed. Use the dedicated git "
        + "tools instead: git_status, git_diff, git_log, git_commit, git_push, "
        + "git_init. git_checkout, git_pull and branch creation run only with "
        + "direct permission from the user in this dialogue. Never restore a "
        + "damaged file with checkout; repair it manually, one file at a time."

    /// Refusal for checkout used as a file restore.
    ///
    /// - Input: none.
    /// - Output: the fixed file-restore refusal.
    /// - What: stays blocked even with approval because it is not a branch
    ///   operation at all.
    /// - Dependencies: none.
    private static let fileRestoreRefusal = "error: git_checkout with a "
        + "path/flag argument is a file restore and is blocked even after "
        + "approval. Restore a damaged file manually, one file at a time; never "
        + "use checkout to undo edits. The tool was not executed."
}

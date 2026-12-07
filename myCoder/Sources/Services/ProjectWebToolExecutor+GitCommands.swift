import Foundation

/// Git command lines for the dedicated agent git tools.
///
/// The app-level `GitToolPolicy` is the gate, so these commands call the real
/// local git binary directly. A PATH wrapper that forbids free actions (for
/// example `git init`) must not break the dedicated tools, and every
/// model-supplied argument is still shell-quoted.
extension ProjectWebToolExecutor {

    /// Absolute path to the real git binary.
    static let gitExecutable = "/usr/bin/git"

    /// `git status`, free at every access level.
    ///
    /// - Input: none.
    /// - Output: the shell command line.
    /// - What: read-only working-tree status.
    /// - Dependencies: `/usr/bin/git`.
    static func gitStatusCommand() -> String {
        "\(gitExecutable) status"
    }

    /// `git diff`, optionally staged.
    ///
    /// - Input: whether to show the index instead of the working tree.
    /// - Output: the shell command line.
    /// - What: read-only diff query.
    /// - Dependencies: `/usr/bin/git`.
    static func gitDiffCommand(staged: Bool) -> String {
        staged ? "\(gitExecutable) diff --cached" : "\(gitExecutable) diff"
    }

    /// `git init`, free per host policy.
    ///
    /// - Input: none.
    /// - Output: the shell command line.
    /// - What: creates a repository in the project root; idempotent.
    /// - Dependencies: `/usr/bin/git`.
    static func gitInitCommand() -> String {
        "\(gitExecutable) init"
    }

    /// Bounded `git log --oneline`.
    ///
    /// - Input: model-supplied limit.
    /// - Output: the shell command line with digits only.
    /// - What: read-only history query; non-numeric limits fall back to 10.
    /// - Dependencies: `sanitizedNumber`.
    static func gitLogCommand(limit: String) -> String {
        "\(gitExecutable) log --oneline -\(sanitizedNumber(limit, fallback: 10))"
    }

    /// `git branch` listing or `git checkout -b` creation.
    ///
    /// - Input: optional branch name and create flag.
    /// - Output: the shell command line.
    /// - What: creation needs direct user approval (host policy); listing is
    ///   read-only.
    /// - Dependencies: `shellQuoted`.
    static func gitBranchCommand(branch: String?, create: Bool) -> String {
        if let branch, create {
            return "\(gitExecutable) checkout -b \(shellQuoted(branch))"
        }
        return "\(gitExecutable) branch"
    }

    /// `git checkout <branch>`.
    ///
    /// - Input: branch name.
    /// - Output: the shell command line with the branch quoted.
    /// - What: guarded by `GitToolPolicy`; never used for file restore.
    /// - Dependencies: `shellQuoted`.
    static func gitCheckoutCommand(branch: String) -> String {
        "\(gitExecutable) checkout \(shellQuoted(branch))"
    }

    /// `git add -A && git commit -m <message>` when requested.
    ///
    /// - Input: commit message and add-all flag.
    /// - Output: the shell command line with the message quoted.
    /// - What: free commit action; the message can never break out of quotes.
    /// - Dependencies: `shellQuoted`.
    static func gitCommitCommand(message: String, addAll: Bool) -> String {
        let addPart = addAll ? "\(gitExecutable) add -A && " : ""
        return "\(addPart)\(gitExecutable) commit -m \(shellQuoted(message))"
    }

    /// `git push|pull <remote> [branch]`.
    ///
    /// - Input: verb, remote and optional branch.
    /// - Output: the shell command line with remote/branch quoted.
    /// - What: Round 29 regression guard for model-emitted arguments.
    /// - Dependencies: `shellQuoted`.
    static func gitRemoteRefCommand(_ verb: String, remote: String, branch: String) -> String {
        // Round 29 regression restored 2026-09-06: remote/branch come from
        // MODEL-EMITTED tool arguments; an unquoted value executes arbitrary
        // shell (`remote: "origin; evil"`). Both parts are shell-quoted.
        let branchPart = branch.isEmpty ? "" : " \(shellQuoted(branch))"
        return "\(verb) \(shellQuoted(remote))\(branchPart)"
    }
}

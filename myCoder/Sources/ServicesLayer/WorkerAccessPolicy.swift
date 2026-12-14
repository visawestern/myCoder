import Foundation
import MyCoderCore
import MyCoderStorage

/// Filesystem boundary for a worktree worker: once a sub-agent runs in an
/// isolated worktree, every file it touches must stay inside that worktree.
/// The check resolves symlinks, so a link planted in the worktree cannot
/// lead a write back into the main checkout.
package enum WorkerAccessPolicy {

    package enum Decision: Equatable {
        case allow
        case deny(String)

        package var isAllowed: Bool { self == .allow }
    }

    /// - Input: the requested path (absolute or relative to the worker root)
    ///   and the worker's worktree root.
    /// - Output: allow only when the canonical target is inside the root.
    /// - What: canonicalises root and target, then does a path-prefix check.
    /// - Dependencies: `canonical`.
    package static func decide(path: String, worktreeRoot: String) -> Decision {
        let rawRoot = worktreeRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawRoot.isEmpty else { return .deny("no worker worktree configured") }
        let root = canonical(rawRoot)
        guard !root.isEmpty else { return .deny("no worker worktree configured") }
        let rawTarget: String
        if path.hasPrefix("/") || path.hasPrefix("~") {
            rawTarget = (path as NSString).expandingTildeInPath
        } else {
            rawTarget = (root as NSString).appendingPathComponent(path)
        }
        let target = canonical(rawTarget)
        guard target == root || target.hasPrefix(root + "/") else {
            return .deny("outside the worker worktree: \(path)")
        }
        return .allow
    }

    /// - Input: any path.
    /// - Output: standardised path with symlinks resolved.
    /// - What: resolves the deepest existing ancestor and re-appends the
    ///   missing tail, so a planted link cannot hide behind a missing file.
    /// - Dependencies: `FileManager`, `URL`.
    package static func canonical(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        guard !standardized.isEmpty else { return "" }
        var url = URL(fileURLWithPath: standardized)
        var missingComponents: [String] = []
        while !FileManager.default.fileExists(atPath: url.path),
              url.pathComponents.count > 1 {
            missingComponents.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        let resolved = url.resolvingSymlinksInPath().path
        return missingComponents.reduce(resolved) { $0 + "/" + $1 }
    }

    /// - Input: a shell command a worker wants to run and its worktree root.
    /// - Output: allow only when nothing in the command can leave the root.
    /// - What: token-based heuristics (F-WT-1/F-MD-3): the old regex
    ///   lookbehind missed `>/` redirects, mid-path `..`, a bare `/` and
    ///   computed paths (`$(dirname "$PWD")`). Now every token (split on
    ///   shell metacharacters) is checked: `..` path components, absolute
    ///   paths through `decide`, `$(…)` substitutions and `$VAR` expansions
    ///   are denied. This boundary is the ONLY guard for worker shell
    ///   (commands run pre-approved), so it errs toward deny.
    ///   Audit 2026-12-11 (F08): quotes and backslashes are removed before
    ///   tokenizing (the shell joins `.""./..` back into `../..`), `//path`
    ///   is checked (URLs are cut out first instead), paths glued to a flag
    ///   or `@` (`-o/x`, `@/etc/passwd`) are checked, and `cd`/`pushd`
    ///   without a target or with `-`, plus `popd`, are denied.
    /// - Dependencies: `decide`, `ShellCommandScanner`.
    package static func decideCommand(_ command: String, worktreeRoot: String) -> Decision {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .allow }
        if trimmed.contains("~") {
            return .deny("shell command may leave the worker worktree (~/$HOME)")
        }
        if let reason = directoryChangeOutsideRoot(trimmed) { return .deny(reason) }
        let delimiters: Set<Character> = [
            " ", "\t", "\n", "\r", ";", "|", "&", "<", ">", "(", ")", "`", "=", ":",
        ]
        for tokenSubstring in dequotedWithoutURLs(trimmed).split(whereSeparator: { delimiters.contains($0) }) {
            let token = String(tokenSubstring)
            if token.contains("$(") {
                return .deny("shell command may compute paths outside the worktree (command substitution)")
            }
            if let dollar = token.firstIndex(of: "$") {
                let next = token[token.index(after: dollar)...].first
                if let next, next.isLetter || next.isNumber || next == "_" || next == "{" {
                    return .deny("shell command uses variables that may expand outside the worktree: \(token)")
                }
            }
            if token.split(separator: "/").contains("..") {
                return .deny("shell command may leave the worker worktree (..)")
            }
            if let path = absolutePathCandidate(in: token),
               !decide(path: path, worktreeRoot: worktreeRoot).isAllowed {
                return .deny("shell command touches a path outside the worker worktree: \(token)")
            }
        }
        return .allow
    }

    /// - Input: a full command line.
    /// - Output: the line with `scheme://…` URLs replaced by a space and
    ///   every quote and backslash removed.
    /// - What: the shell concatenates adjacent quoted pieces (`."".` is `..`),
    ///   so the boundary must look at the joined text. URLs are cut first so
    ///   their `//host` part is not mistaken for an absolute path.
    /// - Dependencies: `NSRegularExpression`.
    package static func dequotedWithoutURLs(_ command: String) -> String {
        var text = command
        if let regex = try? NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9+.-]*://[^\s"'`;|&<>()]*"#) {
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        return text.filter { $0 != "\"" && $0 != "'" && $0 != "\\" }
    }

    /// - Input: one token of a dequoted command.
    /// - Output: the absolute path the token refers to, or nil.
    /// - What: `/x`, `//x`, and a path glued to a flag or `@`
    ///   (`-o/x`, `--out/x`, `@/etc/passwd`).
    /// - Dependencies: none.
    package static func absolutePathCandidate(in token: String) -> String? {
        if token.hasPrefix("/") { return token }
        guard let slash = token.firstIndex(of: "/") else { return nil }
        let prefix = token[..<slash]
        guard prefix.hasPrefix("-") || prefix.hasPrefix("@") || prefix.hasPrefix("+") else { return nil }
        return String(token[slash...])
    }

    /// - Input: a full command line.
    /// - Output: a deny reason, or nil.
    /// - What: a bare `cd` goes to $HOME and `cd -` to the previous
    ///   directory; after that, relative paths act outside the worktree.
    ///   `popd` returns to an unknown directory too.
    /// - Dependencies: `ShellCommandScanner`.
    package static func directoryChangeOutsideRoot(_ command: String) -> String? {
        for words in ShellCommandScanner.scan(command).subcommands where !words.isEmpty {
            guard let index = ShellCommandScanner.effectiveCommandIndex(in: words) else { continue }
            let name = words[index].lowercased()
            let operands = words[(index + 1)...].filter { !$0.hasPrefix("-") || $0 == "-" }
            if name == "popd" {
                return "shell command may leave the worker worktree (popd)"
            }
            if (name == "cd" || name == "pushd"), operands.isEmpty || operands.first == "-" {
                return "shell command may leave the worker worktree (\(name) without a target)"
            }
        }
        return nil
    }
}

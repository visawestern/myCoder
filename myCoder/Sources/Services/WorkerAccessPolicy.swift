import Foundation

/// Filesystem boundary for a worktree worker: once a sub-agent runs in an
/// isolated worktree, every file it touches must stay inside that worktree.
/// The check resolves symlinks, so a link planted in the worktree cannot
/// lead a write back into the main checkout.
enum WorkerAccessPolicy {

    enum Decision: Equatable {
        case allow
        case deny(String)

        var isAllowed: Bool { self == .allow }
    }

    /// - Input: the requested path (absolute or relative to the worker root)
    ///   and the worker's worktree root.
    /// - Output: allow only when the canonical target is inside the root.
    /// - What: canonicalises root and target, then does a path-prefix check.
    /// - Dependencies: `canonical`.
    static func decide(path: String, worktreeRoot: String) -> Decision {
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
    static func canonical(_ path: String) -> String {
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
    ///   shell metacharacters) is checked: `..` path components, leading-`/`
    ///   paths through `decide`, `$(…)` substitutions and `$VAR` expansions
    ///   are denied. This boundary is the ONLY guard for worker shell
    ///   (commands run pre-approved), so it errs toward deny.
    /// - Dependencies: `decide`.
    static func decideCommand(_ command: String, worktreeRoot: String) -> Decision {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .allow }
        if trimmed.contains("~") {
            return .deny("shell command may leave the worker worktree (~/$HOME)")
        }
        let delimiters: Set<Character> = [
            " ", "\t", "\n", "\r", ";", "|", "&", "<", ">", "(", ")", "`", "\"", "'", "=", ":",
        ]
        for tokenSubstring in trimmed.split(whereSeparator: { delimiters.contains($0) }) {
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
            if token.hasPrefix("/"), !token.hasPrefix("//") {
                if !decide(path: token, worktreeRoot: worktreeRoot).isAllowed {
                    return .deny("shell command touches a path outside the worker worktree: \(token)")
                }
            }
        }
        return .allow
    }
}

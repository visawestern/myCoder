import Foundation

/// File-level conflict analysis for a new directive: which files it names,
/// whether it intends to change anything, and whether it may safely run in
/// parallel with the turn that is already running.
///
/// Conservative by design: "unknown" is treated as a conflict, because a
/// wrongly parallelised write corrupts work, while a wrongly deferred task
/// only waits.
package enum TaskConflictLogic {

    /// Markers of a directive that changes something (RU/EN).
    package static let mutationMarkers = [
        "добавь", "измени", "исправь", "удали", "переименуй", "создай",
        "напиши", "реализуй", "починь", "поправь", "обнови", "внедри",
        "add", "change", "fix", "create", "delete", "rename", "implement",
        "write", "edit", "remove", "refactor", "update", "build",
    ]

    ///   IPs/versions (an extension must contain a letter), keeps paths with a
    ///   slash or a bare file name with an extension.
    /// - Input: free text of the directive.
    /// - Output: file-like tokens found in the text (not normalised).
    /// - What: splits on whitespace, strips wrapping punctuation, drops URLs,
    /// - Dependencies: text
    package static func explicitPaths(in text: String) -> Set<String> {
        var paths: Set<String> = []
        let pieces = text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" })
        for piece in pieces {
            var token = String(piece)
            token = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{}<>«»"))
            guard token.count >= 3 else { continue }
            let lower = token.lowercased()
            guard !lower.hasPrefix("http"), !lower.contains("://") else { continue }
            let hasSlash = token.contains("/")
            guard hasSlash || token.contains(".") else { continue }
            // Extension (after the last dot) must exist and contain a letter:
            // rejects 127.0.0.1 and v1.2.
            guard let dot = token.lastIndex(of: ".") else { continue }
            let ext = token[token.index(after: dot)...]
            guard (1...8).contains(ext.count),
                  ext.contains(where: { $0.isLetter }) else { continue }
            paths.insert(token)
        }
        return paths
    }

    ///   is still a mutation (the caller treats unknown files as a conflict).
    /// - Input: free text of the directive.
    /// - Output: true when the text asks for a change.
    /// - What: case-insensitive marker search; a mutation without named files
    /// - Dependencies: mutationMarkers
    package static func isMutationIntent(_ text: String) -> Bool {
        let lower = text.lowercased()
        return mutationMarkers.contains { lower.contains($0) }
    }

    /// - Input: raw paths and the project root.
    /// - Output: absolute, standardised paths with `..`/`.` resolved.
    /// - What: makes paths absolute and standardised
    /// - Dependencies: projectRoot
    package static func normalize(_ paths: Set<String>, projectRoot: String) -> Set<String> {
        Set(paths.map { path in
            let absolute: String
            if path.hasPrefix("/") {
                absolute = path
            } else if path.hasPrefix("~") {
                absolute = (path as NSString).expandingTildeInPath
            } else {
                absolute = (projectRoot as NSString).appendingPathComponent(path)
            }
            return (absolute as NSString).standardizingPath
        })
    }

    /// - Input: two already-normalised path sets.
    /// - Output: their intersection.
    /// - What: returns the intersection
    /// - Dependencies: none
    package static func overlap(targets: Set<String>, touched: Set<String>) -> Set<String> {
        targets.intersection(touched)
    }

    ///   mutates, and whether isolated worktrees are available.
    ///   running turn.
    ///   mutation is a conflict; any overlap with the running turn is a
    ///   conflict.
    /// - Input: normalised target/touched files, whether the directive
    /// - Output: true only when running in parallel cannot corrupt the
    /// - What: mutations need worktree isolation; unknown targets plus a
    /// - Dependencies: overlap
    package static func mayRunInParallel(targets: Set<String>,
                                 touched: Set<String>,
                                 mutationIntent: Bool,
                                 worktreeMode: Bool) -> Bool {
        if mutationIntent && !worktreeMode { return false }
        if mutationIntent && targets.isEmpty { return false }
        if !overlap(targets: targets, touched: touched).isEmpty { return false }
        return true
    }
}

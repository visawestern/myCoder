import Foundation

/// Rule for optional tries that would swallow errors without explanation.
extension LintRules {
    /// - Input: path and complete source lines (split at LF).
    /// - Output: a warning for each optional try without an explanatory comment.
    /// - What: scans executable tokens, including interpolations, instead of matching prose.
    /// - Dependencies: SwiftLintSourceScanner.
    static func unexplainedTryQuestion(path: String, lines: [String]) -> [LintViolation] {
        let source = lines.joined(separator: "\n")
        guard source.contains("try?") else { return [] }
        var scanner = SwiftLintSourceScanner(source)
        return scanner.unexplainedOptionalTryLines().map { line in
            LintViolation(rule: "try-question-unexplained", path: path, line: line,
                          message: "try? without `// best-effort: <why>`; handle the error or log it (AppLog.attempt)")
        }
    }
}

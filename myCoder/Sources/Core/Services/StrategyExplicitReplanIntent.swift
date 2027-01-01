import Foundation

/// Narrow genuine-human plan-edit intent. This is not a general text command
/// parser or permission grant; callers still need the actual original composer owner.
package enum StrategyExplicitReplanIntent {
    /// - Input: exact authored text from the host (never worker output).
    /// - Output: whether it is an unambiguous direct revise-the-plan imperative.
    /// - What: ordinary why/research, quotations, conditional and negative phrases do not qualify.
    /// - Dependencies: bounded literal allowlist and Unicode whitespace handling.
    package static func matches(_ original: String) -> Bool {
        guard original.utf8.count <= 256, !original.utf8.contains(0),
              !original.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }),
              !original.contains(where: { "`'\"«»“”‘’?".contains($0) })
        else { return false }
        var text = original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while let last = text.last, last == "." || last == "!" {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.hasPrefix("пожалуйста, ") { text.removeFirst("пожалуйста, ".count) }
        if text.hasPrefix("please ") { text.removeFirst("please ".count) }
        return [
            "пересмотри и скорректируй план",
            "пересмотри план и скорректируй его",
            "пересмотри и обнови план",
            "review and revise the plan",
            "review and adjust the plan",
            "reconsider and update the plan",
            "reconsider and revise the plan"
        ].contains(text)
    }
}

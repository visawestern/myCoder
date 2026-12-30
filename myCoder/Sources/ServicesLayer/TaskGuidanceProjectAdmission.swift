import Foundation
import MyCoderCore

/// Project-specific host policy must not disappear merely because the new
/// recommendation uses a narrower lexical vocabulary than the existing harness.
package enum ProjectTaskGuidanceAdmission {
    /// - Input: typed recommendation, actual legacy project decision and exact authored prompt.
    /// - Output: whether the bounded discussion profile may replace legacy instructions.
    /// - What: preserve specifically classified code work for a neutral or mixed affirmative request.
    /// - Dependencies: TaskGuidanceProfileSelection and bounded authored intent cues.
    package static func permits(_ recommendation: TaskGuidanceProfileSelection.Recommendation,
                        legacyDecision: HarnessDecision, originalPrompt: String) -> Bool {
        let discussion: [TaskGuidanceProfile] = [.conversation, .brainstorm, .research, .deepResearch]
        guard discussion.contains(recommendation.recommendedProfile) else { return false }
        // General fallback capabilities alone never create coding intent.
        guard !legacyDecision.isGeneral, legacyDecision.changesCode else { return true }
        guard let cues = authoredCues(originalPrompt) else { return false }
        // A clear read-only qualification must not reintroduce the generic
        // code workflow even if the older lexical classifier saw "fix".
        if cues.readOnly { return true }
        return recommendation.source != .neutralFallback && !cues.mixedExecution
    }

    /// - Input: bounded authored text, including optional quotations and explicit action connectors.
    /// - Output: narrow read-only veto or affirmative follow-on action; no inferred execution grant.
    /// - What: detect "investigate and fix" without treating discussion about a fix as execution.
    /// - Dependencies: literal phrase boundaries, quote removal and UTF-8 length limit.
    private static func authoredCues(_ prompt: String) -> (readOnly: Bool, mixedExecution: Bool)? {
        guard let words = unquotedWords(prompt) else { return nil }
        let text = " " + words.joined(separator: " ") + " "
        /// - Input: one bounded lowercase whole-word phrase.
        /// - Output: whether this authored cue is present outside quotations.
        /// - What: avoid accidental substring matches.
        /// - Dependencies: unquoted words with surrounding spaces.
        func has(_ phrase: String) -> Bool { text.contains(" " + phrase + " ") }
        let readOnly = [
            "without editing", "do not edit", "don't edit", "do not modify", "don't modify",
            "do not change code", "don't change code", "only discuss", "only explain", "no code",
            "не меняй код", "код не меняй", "не редактируй", "не пиши код", "только обсудим", "только объясни"
        ].contains(where: has)
        let englishConnectors = ["and", "then", "after that"]
        let englishActions = ["fix", "repair", "implement", "refactor", "patch", "add", "change", "update",
                              "write code", "write the code", "write tests"]
        let russianConnectors = ["и", "затем", "потом", "после этого"]
        let russianActions = ["исправь", "почини", "реализуй", "добавь", "перепиши", "измени", "внедри", "отладь"]
        let mixed = englishConnectors.contains { connector in
            englishActions.contains { has(connector + " " + $0) }
        } || russianConnectors.contains { connector in
            russianActions.contains { has(connector + " " + $0) }
        }
        return (readOnly, mixed)
    }

    /// - Input: exact authored text.
    /// - Output: unquoted lowercase words, or nil for an unclosed/oversize literal.
    /// - What: quoted examples are not affirmative instructions; retain apostrophes in contractions.
    /// - Dependencies: Unicode Character boundaries and fixed quotation pairs.
    private static func unquotedWords(_ prompt: String) -> [String]? {
        guard prompt.utf8.count <= 4096 else { return nil }
        let chars = Array(prompt.lowercased())
        let quotationPairs: [Character: Character] = ["\"": "\"", "“": "”", "«": "»",
                                                      "‘": "’", "'": "'", "`": "`"]
        var unquoted = ""
        var closing: Character?
        for index in chars.indices {
            let ch = chars[index]
            if let end = closing {
                if ch == end {
                    closing = nil
                    unquoted.append(" ")
                }
                continue
            }
            let apostrophe = ch == "'" || ch == "’"
            if apostrophe, index > 0, index + 1 < chars.count,
               chars[index - 1].isLetter, chars[index + 1].isLetter {
                unquoted.append("'")
            } else if let end = quotationPairs[ch] {
                closing = end
                unquoted.append(" ")
            } else {
                unquoted.append(ch)
            }
        }
        guard closing == nil else { return nil }
        return unquoted.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
}

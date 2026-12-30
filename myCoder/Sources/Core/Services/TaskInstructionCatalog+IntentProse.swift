import Foundation

extension TaskInstructionCatalog {
    /// - Input: authored request containing prose, file names, quoted examples and optional fenced/inline code.
    /// - Output: a separate lexical-only classification string; never used as model input or stored history.
    /// - What: mask code and references rather than treat a filename or quoted example as an affirmative request.
    /// - Dependencies: exact Character boundaries and literal quote/backtick delimiters.
    static func intentProse(_ message: String) -> String {
        visibleIntentProse(message).split(whereSeparator: { $0.isWhitespace }).map { intentToken(String($0)) }.joined(separator: " ")
    }

    /// - Input: original authored text.
    /// - Output: prose-only projection with literal fences and quoted examples masked.
    /// - What: this is for intent matching only, not the model or history.
    /// - Dependencies: Character scanning and quote delimiters.
    private static func visibleIntentProse(_ message: String) -> String {
        let chars = Array(message)
        var prose = ""
        var index = 0
        var codeDelimiter: Character?
        var codeWidth = 0
        var quoteEnd: Character?
        let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "«": "»"]
        while index < chars.count {
            let character = chars[index]
            if let delimiter = codeDelimiter {
                if character == delimiter {
                    var end = index + 1
                    while end < chars.count, chars[end] == delimiter { end += 1 }
                    if end - index == codeWidth {
                        codeDelimiter = nil
                        prose.append(" ")
                    }
                    index = end
                } else { index += 1 }
                continue
            }
            if let close = quoteEnd {
                if character == close && (index == 0 || chars[index - 1] != "\\") {
                    quoteEnd = nil
                    prose.append(" ")
                }
                index += 1
                continue
            }
            if character == "`" || character == "~" {
                var end = index + 1
                while end < chars.count, chars[end] == character { end += 1 }
                if character == "`" || end - index >= 3 {
                    codeDelimiter = character
                    codeWidth = end - index
                    prose.append(" ")
                    index = end
                    continue
                }
            }
            // A straight apostrophe following a word is punctuation, not
            // an opening quote (don't / users' settings).
            let apostrophe = character == "'" && index > 0
                && (chars[index - 1].isLetter || chars[index - 1].isNumber)
            if let close = quotes[character], !apostrophe {
                quoteEnd = close
                prose.append(" ")
            } else {
                prose.append(character)
            }
            index += 1
        }
        return prose
    }

    /// - Input: one classified prose token.
    /// - Output: the same token or a masked file/path/identifier.
    /// - What: preserve natural action words, but do not classify a filename as an instruction.
    /// - Dependencies: exact punctuation and ASCII extension morphology.
    private static func intentToken(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;()[]{}<>!?"))
        // Paths, URLs, binary/code identifiers and dotted references are
        // evidence about a task, not affirmative action words.
        if trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("_") {
            return " "
        }
        if let dot = trimmed.lastIndex(of: "."), dot != trimmed.startIndex {
            let suffix = trimmed[trimmed.index(after: dot)...]
            if !suffix.isEmpty && suffix.utf8.count <= 16
                && suffix.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) {
                return " "
            }
        }
        return text
    }
}

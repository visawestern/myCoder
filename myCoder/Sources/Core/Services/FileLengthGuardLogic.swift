import Foundation

/// Pre-write module budget for model-driven code edits.
///
/// Unless the user explicitly requests a single file, avoid source files above
/// 600 physical lines. The executor asks this type before touching disk; a
/// refusal is returned to the model with the exact path, the resulting line
/// count and the required next step (split the file logically, update
/// imports/references/call sites, then retry).
package enum FileLengthGuardLogic {

    /// - Input: Original human request for this turn.
    /// - Output: Whether the deliverable must remain in one file.
    /// - What: Override only the formatting budget, never tool authorization.
    /// - Dependencies: TaskInstructionCatalog.intentProse and Foundation regular expressions.
    package static func requestsSingleFile(_ request: String) -> Bool {
        // This projection is only for the budget exception. Quoted examples,
        // code and filenames must never turn a mention into a delivery constraint.
        let prose = TaskInstructionCatalog.intentProse(request)
        let clauses = prose.split { ".!?;,\n\r！？".contains($0) }
        var requested = false
        for raw in clauses {
            let clause = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if retractedStandaloneDirective(clause) { return false }
            let question = raw.endIndex < prose.endIndex && "?？".contains(prose[raw.endIndex])
            var cursor = clause.startIndex
            while cursor < clause.endIndex,
                  let range = clause.range(of: singleFilePhrase, options: .regularExpression,
                                           range: cursor..<clause.endIndex) {
                let before = String(clause[..<range.lowerBound])
                let after = String(clause[range.upperBound...])
                if negatedStandalonePhrase(before: before, after: after) { return false }
                if affirmativeStandalonePhrase(String(clause[range]), before: before,
                                               after: after, question: question) { requested = true }
                cursor = range.upperBound
            }
        }
        return requested
    }

    private static let singleFilePhrase = #"(?i)\b(?:stand[ -]?alone|single[ -]file|self[ -]contained|one (?:html )?file|од(?:ин|ном|ним) (?:html[- ])?файл(?:е|ом)?|однофайлов\w*|самодостаточн\w* (?:html|файл)\w*)\b"#

    /// - Input: one unquoted clause surrounding a recognized single-file phrase.
    /// - Output: true when this occurrence explicitly rejects the format.
    /// - What: negative action and format cues bind immediately to this phrase, not unrelated no-network constraints.
    /// - Dependencies: Foundation regular expressions.
    private static func negatedStandalonePhrase(before: String, after: String) -> Bool {
        let englishAction = #"(?i)\b(?:do\s+not|don['’]t|never)\s+(?:create|make|build|write|generate|produce|deliver|save|provide|give|implement|keep|use|update|edit|append|change|modify|repair|fix|render|export|return|want|need)\b(?:\s+(?:it|this|that|a|an|the|any|as|in|to|into|another|new|single|code|project|app|application|solution|result|deliverable|final))*\s*$"#
        let russianAction = #"(?i)\bне\s+(?:(?:надо|нужно|следует)\s+)?(?:создавай|создавать|сделай|сделать|делай|делать|пиши|писать|реализуй|реализовать|дели|сохраняй|сохранять|оставляй|оставлять|используй|использовать|делай|хочу)\b(?:\s+(?:это|его|её|в|как|отдельный|новый|результат|файл))*\s*$"#
        let exclusion = #"(?i)\b(?:no|not|avoid|instead\s+of|without|не|нет|без)\b(?:\s+(?:a|an|the|any|in|as|в|как|нужно|надо|нужен|нужна|хочу|отдельный))*\s*$"#
        let following = #"(?i)\b(?:(?:is|are|was|were)\s+not\s+(?:needed|required|wanted|allowed|necessary)|(?:isn['’]t|aren['’]t)\s+(?:needed|required|wanted|allowed|necessary)|not\s+(?:needed|required|wanted|allowed|necessary)|не\s+(?:нуж\w*|надо|нужно|требу\w*|подход\w*))\b"#
        return [englishAction, russianAction, exclusion].contains { before.range(of: $0, options: .regularExpression) != nil }
            || after.range(of: following, options: .regularExpression) != nil
    }

    /// - Input: matched format and visible prose on both sides of it.
    /// - Output: true for a direct delivery instruction or literal format shorthand, not a question about the format.
    /// - What: distinguish an authored requirement from discussion, reporting, examples or standalone app mode.
    /// - Dependencies: standaloneArtifact, Foundation regular expressions and exact clause boundary.
    private static func affirmativeStandalonePhrase(_ phrase: String, before: String, after: String, question: Bool) -> Bool {
        guard standaloneArtifact(phrase, after: after) else { return false }
        let discussion = #"(?i)\b(?:(?:plan|proposal|outline|explanation|definition|comparison|discussion|example|guide|report)\s+(?:to|for|of|about|on)|(?:to\s+)?(?:compare|explain|discuss|research|investigate|understand)|(?:план|описание|объяснение|пример|сравнение|руководство)\s+(?:для|по|о)|(?:обсудить|сравнить|исследовать|понять|объяснить|изучить))\b"#
        guard before.range(of: discussion, options: .regularExpression) == nil else { return false }
        let direct = #"(?i)^\s*(?:[-*•]\s+)?(?:(?:please|kindly|пожалуйста)\s+)?(?:(?:can|could|would|will)\s+you\s+)?(?:(?:please|kindly)\s+)?(?:create|make|build|write|generate|produce|deliver|save|provide|give|implement|keep|use|update|edit|append|change|modify|repair|fix|render|export|return|i\s+(?:want|need)|создай|сделай|напиши|реализуй|сгенерируй|выдай|сохрани|оставь|обнови|исправь|добавь|допиши|измени|подготовь|отдай|выпусти|нужно|надо|нужен|нужна|хочу|давай)\b"#
        if before.range(of: direct, options: .regularExpression) != nil { return true }
        guard !question else { return false }
        let shorthand = #"(?i)^\s*(?:[-*•]\s+)?(?:(?:in|as|в|all\s+code\s+in|everything\s+in|весь\s+код\s+в|всё\s+в|все\s+в|format\s*:|delivery\s*:|формат\s*:|результат\s+в)\s*)?$"#
        let artifact = #"(?i)^\s*(?:(?:html|htm|file|document|script|page|app|application|файл\w*|документ\w*|скрипт\w*|страниц\w*|приложени\w*)\s*)*(?::.*)?$"#
        return before.range(of: shorthand, options: .regularExpression) != nil
            && after.range(of: artifact, options: .regularExpression) != nil
    }

    /// - Input: the recognized single-file phrase and its immediate tail.
    /// - Output: true for an explicit one-file phrase or an unambiguous standalone artifact.
    /// - What: standalone mode, agent or app is not necessarily a single physical file.
    /// - Dependencies: existing format vocabulary and Foundation regular expressions.
    private static func standaloneArtifact(_ phrase: String, after: String) -> Bool {
        let lower = phrase.lowercased()
        guard lower.hasPrefix("stand") || lower.hasPrefix("self") else { return true }
        let tail = after.trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.isEmpty { return true }
        return tail.range(of: #"(?i)^(?:html|htm|file|document|script|page|файл\w*|html[- ]?файл\w*|документ\w*|скрипт\w*|страниц\w*)\b"#,
                          options: .regularExpression) != nil
    }

    /// - Input: one visible prose clause, including a potential second thought.
    /// - Output: true for a complete, explicit cancellation of the preceding request.
    /// - What: retain cancellation rather than treating earlier positive wording as authority.
    /// - Dependencies: fixed exact cancellation phrases.
    private static func retractedStandaloneDirective(_ clause: String) -> Bool {
        ["cancel that", "never mind", "don't do it", "don’t do it", "do not do it",
         "отмени это", "не делай этого", "стоп", "stop"].contains(clause.lowercased())
    }

    /// Maximum physical lines for a source file.
    package static let lineLimit = 600

    /// Source-file extensions covered by the module budget. Documentation,
    /// data and configuration files are intentionally excluded: the rule is
    /// about code modules, not about generated reports or plans.
    package static let sourceExtensions: Set<String> = [
        "asm", "bash", "c", "cc", "cjs", "clj", "cljc", "cljs", "cpp", "cs",
        "cxx", "dart", "edn", "elm", "erl", "ex", "exs", "fish", "fs", "fsx",
        "go", "gradle", "groovy", "h", "hpp", "hrl", "hs", "htm", "html",
        "java", "jl", "js", "jsx", "kt", "kts", "less", "lhs", "lua", "m",
        "mjs", "mm", "mts", "nim", "php", "pl", "pm", "ps1", "py", "r", "rb",
        "rs", "s", "sass", "scala", "scss", "sh", "sol", "sql", "svelte",
        "swift", "ts", "tsx", "v", "vb", "vue", "zig", "zsh"
    ]

    /// Physical line count, same definition as `wc -l` and the repository's
    /// `ModuleSizeRatchetTests`: the number of newline characters.
    /// Input: file text. Output: newline count. Dependencies: none.
    /// - Input: `text` — String
    /// - Output: Int
    /// - What: Physical line count, same definition as `wc -l` and the repository's `ModuleSizeRatchetTests`: the number of newline characters.
    /// - Dependencies: нет
    package static func lineCount(_ text: String) -> Int {
        text.utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    /// Whether a path names a source file covered by the module budget.
    /// Input: project-relative or absolute path. Output: true for a known
    /// code extension (case-insensitive). Dependencies: none.
    /// - Input: `path` — String
    /// - Output: Bool
    /// - What: Whether a path names a source file covered by the module budget. code extension (case-insensitive). Dependencies: none.
    /// - Dependencies: нет
    package static func isSourceFile(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return sourceExtensions.contains(ext)
    }

    /// Refusal for a mutation that would leave a source file over budget.
    /// Input: the tool name, the display path and the full resulting text.
    /// Output: nil when the mutation is allowed; otherwise an actionable
    /// `error:` line. Dependencies: `isSourceFile`, `lineCount`.
    /// - Input: `action` — String, `path` — String, `content` — String
    /// - Output: String?
    /// - What: Refusal for a mutation that would leave a source file over budget. `error:` line. Dependencies: `isSourceFile`, `lineCount`.
    /// - Dependencies: `Split`, `Do`
    package static func refusal(action: String, path: String, content: String, singleFile: Bool = false) -> String? {
        guard !singleFile else { return nil }
        guard isSourceFile(path) else { return nil }
        let lines = lineCount(content)
        guard lines > lineLimit else { return nil }
        return """
        error: \(action) refused — \(path) would become \(lines) lines, over the \(lineLimit)-line module budget. \
        Split it logically now: move cohesive types/functions into new files, keep \(path) as the entry point, \
        update imports, references and call sites, then retry this edit. Do not delete working code to shorten it.
        """
    }
}

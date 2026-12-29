import Foundation
import MyCoderCore

/// Ephemeral literal metadata search for a single already user-initiated task.
/// No raw task, conversation, skill body or execution authority is retained.
package struct VersionedSkillTaskRelevanceQuery: Equatable, Sendable {
    package struct Term: Equatable, Hashable, Sendable {
        package let token: String
        /// Only a fixed, reviewed Russian technical word stem can set this.
        package let matchesPrefix: Bool
    }

    package let terms: [Term]
    package let stack: String?
    package let tag: String?
    package let limit: Int
    /// True when additional meaningful terms were omitted by the top-term bound.
    package let omittedAdditionalTerms: Bool

    private static let inputBytes = 2_048
    private static let topResultLimit = 8
    private static let stopwords: Set<String> = [
        "a", "an", "the", "and", "or", "not", "but", "to", "of", "for", "with", "on", "in", "as",
        "from", "by", "is", "are", "be", "been", "this", "that", "it", "its", "my", "our", "your", "me",
        "we", "you", "how", "what", "why", "when", "which", "can", "could", "would", "should", "do",
        "does", "did", "need", "want", "please", "help", "make", "fix", "implement", "create", "use",
        "using", "try", "new", "some", "something", "task", "project", "correctly", "again",
        "а", "и", "или", "но", "не", "ни", "в", "во", "на", "по", "из", "от", "до", "за", "со", "с", "у",
        "о", "об", "для", "при", "без", "через", "под", "над", "как", "что", "чтобы", "если", "это",
        "этот", "эта", "эту", "эти", "вот", "так", "мне", "меня", "мы", "ты", "вы", "наш", "мой",
        "нужно", "надо", "хочу", "давай", "пожалуйста", "помоги", "подскажи", "сделай", "сделать",
        "исправь", "исправить", "реализуй", "реализовать", "проверь", "проверить", "новый", "новую",
        "новое", "новые", "правильно", "просто", "задача", "задачу", "проект", "проекте", "снова",
        "локальный", "локально", "локальной", "локального", "лишнего"
    ]

    // A technology family name alone is not task relevance. Narrow to an exactly
    // declared stack when independently known; it is never inferred from prose.
    private static let stackOnlyWords: Set<String> = [
        "swift", "swiftui", "swiftpm", "rust", "cargo", "flutter", "dart", "typescript", "javascript",
        "python", "java", "kotlin", "react", "vue", "csharp", "dotnet", "sql", "pandas", "numpy",
        "macos", "ios", "js", "ts", "cpp", "golang"
    ]

    // Deliberately small explicit lexical table, not a general Russian stemmer
    // or semantic classifier. Prefix operators are generated only from these
    // fixed words, never from unknown punctuation or newly supplied syntax.
    private static let russianTechnicalStems = [
        "асинхрон", "отмен", "владен", "заимств", "сериализац", "десериализац", "локализац",
        "индексир", "агрегир", "пагинац", "параллел", "типизац", "неизменяем"
    ]

    /// - Input: one bounded local task string and optional exact declared labels.
    /// - Output: ephemeral normalized query, including an honest term-cap flag.
    /// - What: reject invalid input, discard generic words, keep only bounded
    ///   literal lexical evidence; no retrieval or action occurs here.
    /// - Dependencies: Unicode scalar tokenization and shared catalog identifiers.
    package init?(taskText: String, stack: String? = nil, tag: String? = nil, limit: Int = 6) {
        guard Self.validFilter(stack), Self.validFilter(tag), taskText.utf8.count <= Self.inputBytes,
              taskText.utf8.elementsEqual(SecretRedactor.redact(taskText).utf8),
              let words = Self.words(taskText, maxBytes: Self.inputBytes),
              let excluded = Self.stackWords(stack) else { return nil }
        var terms: [Term] = []
        var seen = Set<Term>()
        var omitted = false
        for word in words {
            guard !Self.stopwords.contains(word), !Self.stackOnlyWords.contains(word), !excluded.contains(word),
                  word.unicodeScalars.count >= 2,
                  word.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { continue }
            let stem = Self.russianTechnicalStems.first(where: { word.hasPrefix($0) })
            let term = Term(token: stem ?? word, matchesPrefix: stem != nil)
            guard seen.insert(term).inserted else { continue }
            if terms.count == VersionedSkillCatalogLimits.maxSearchTerms {
                omitted = true
            } else {
                terms.append(term)
            }
        }
        self.terms = terms
        self.stack = stack
        self.tag = tag
        self.limit = min(max(1, limit), Self.topResultLimit)
        self.omittedAdditionalTerms = omitted
    }

    /// - Input: one optional declared filter label.
    /// - Output: true only for nil or a valid exact identifier.
    /// - What: no filter normalization, inferred aliases or fallback.
    /// - Dependencies: shared catalog metadata identifier contract.
    private static func validFilter(_ value: String?) -> Bool {
        guard let value else { return true }
        return VersionedSkillCatalogIdentity.validIdentifier(value, maxBytes: 256)
    }

    /// - Input: optional independently known exact stack label.
    /// - Output: its literal words for excluding stack-only match noise.
    /// - What: keep the exact original label separately for SQL filtering.
    /// - Dependencies: the same bounded scalar tokenizer.
    private static func stackWords(_ stack: String?) -> Set<String>? {
        guard let stack else { return [] }
        return words(stack, maxBytes: 256).map { Set($0) }
    }

    /// - Input: bounded task text, not history or an external source.
    /// - Output: Unicode letter/number words or nil on malformed/overlong text.
    /// - What: strip punctuation as separators; do not parse FTS operators.
    /// - Dependencies: NFC, lowercasing, Unicode and byte limits.
    private static func words(_ input: String, maxBytes: Int) -> [String]? {
        guard input.utf8.count <= maxBytes,
              !input.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
              }) else { return nil }
        let normalized = input.precomposedStringWithCanonicalMapping.lowercased()
        guard normalized.utf8.count <= maxBytes else { return nil }
        let wordCharacters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        var words: [String] = []
        var word = ""
        for scalar in normalized.unicodeScalars {
            if wordCharacters.contains(scalar) {
                word.unicodeScalars.append(scalar)
                guard word.utf8.count <= VersionedSkillCatalogLimits.maxSearchTermBytes else { return nil }
            } else if !word.isEmpty {
                words.append(word)
                word = ""
            }
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    /// Generated only from bounded scalar words and a fixed prefix allowlist.
    /// Do not use stack as a scoring-only match or an empty browse fallback.
    var matchExpression: String? {
        guard !terms.isEmpty else { return nil }
        let expression = terms.map(Self.ftsToken).joined(separator: " OR ")
        return "{name summary tags} : (" + expression + ")"
    }

    /// Same descriptive columns and literal syntax as the OR query, one
    /// expression per topic. SQLite verifies evidence rather than guessing it.
    var individualMatchExpressions: [String] {
        terms.map { "{name summary tags} : (" + Self.ftsToken($0) + ")" }
    }

    /// - Input: an internally generated bounded term.
    /// - Output: one quoted literal FTS token, optionally reviewed prefix.
    /// - What: identical syntax in OR ranking and per-topic evidence.
    /// - Dependencies: private term normalization.
    private static func ftsToken(_ term: Term) -> String {
        "\"" + term.token + "\"" + (term.matchesPrefix ? "*" : "")
    }

    /// - Input: two ephemeral local task queries.
    /// - Output: exact filter equality and normalized lexical evidence equality.
    /// - What: retain binary identity even for canonically equivalent labels.
    /// - Dependencies: UTF-8 exact filter equality.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.terms == rhs.terms && same(lhs.stack, rhs.stack) && same(lhs.tag, rhs.tag)
            && lhs.limit == rhs.limit && lhs.omittedAdditionalTerms == rhs.omittedAdditionalTerms
    }

    /// - Input: optional exact declared filter labels.
    /// - Output: equality on original UTF-8, not canonical String equivalence.
    /// - What: avoid accidental association with a different declared identity.
    /// - Dependencies: UTF-8 element equality.
    private static func same(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (left?, right?): return left.utf8.elementsEqual(right.utf8)
        default: return false
        }
    }
}

/// Current immutable editions with local lexical scores only. They certify no
/// compatibility, execution, selection, permission or verified task outcome.
package struct VersionedSkillTaskRelevanceMatch: Equatable, Sendable {
    package let edition: VersionedSkillSearchHit
    /// Exact per-topic FTS evidence from descriptive fields, in query order.
    package let matchedTopics: [VersionedSkillTaskRelevanceQuery.Term]
    /// Single-topic results are weaker lexical suggestions, not discarded.
    package var hasMultipleTopics: Bool { matchedTopics.count >= 2 }
}

package struct VersionedSkillTaskRelevancePage: Equatable, Sendable {
    package let query: VersionedSkillTaskRelevanceQuery
    package let generation: DatabaseStartupReadReceipt
    package let catalogRevision: Int64
    /// Exact non-reusable shelf epoch and revision from the same read transaction.
    /// A later consumer still has to revalidate this receipt before publication.
    package let shelfSnapshot: VersionedSkillShelfSnapshot
    package let matches: [VersionedSkillTaskRelevanceMatch]
    /// Existing exact immutable metadata projection; evidence remains associated
    /// with its corresponding edition in matches.
    package var hits: [VersionedSkillSearchHit] { matches.map(\.edition) }
    /// More local lexical matches exist; callers must not infer that the top
    /// results exhaust all applicable guides or automatically use guide text.
    package let hasMore: Bool
}

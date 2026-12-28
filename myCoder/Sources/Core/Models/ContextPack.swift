import Foundation

/// Типы скомпилированного точечного контекста (вынесены из
/// TurnContextCompiler швом S? раунда 3: нужны Services-слою без
/// зависимости от всего компилятора).
package struct ContextCitation: Equatable, Sendable {
    package let path: String
    package let startLine: Int
    package let endLine: Int
    package let symbol: String?

    package init(path: String, startLine: Int, endLine: Int, symbol: String?) {
        self.path = path
        self.startLine = startLine
        self.endLine = endLine
        self.symbol = symbol
    }
}

package struct ContextSection: Equatable, Sendable {
    /// Заголовок секции графа кода: его пишут сборщики улик, а по нему
    /// журнал и вьюха узнают, был ли граф в паке.
    package static let codeGraphTitle = "Граф кода"
    /// Заголовок секции вопросов харнесса о зависимостях (анализ влияния).
    package static let impactTitle = "Вопросы харнесса о зависимостях"

    package let title: String
    package let body: String

    package init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

package struct DroppedSource: Equatable, Sendable {
    package let path: String
    package let reason: String

    package init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

package struct ContextManifest: Equatable, Sendable {
    /// Paths that really made it into the pack, in order.
    package let included: [String]
    /// Paths that were considered and left out, with the reason.
    package let dropped: [DroppedSource]
    /// How many files were ranked before the budget was applied.
    package let considered: Int

    package init(included: [String], dropped: [DroppedSource], considered: Int) {
        self.included = included
        self.dropped = dropped
        self.considered = considered
    }
}

package struct CompiledContextPack: Equatable, Sendable {
    package let sections: [ContextSection]
    package let citations: [ContextCitation]
    package let unknowns: [String]
    package let manifest: ContextManifest
    package let estimatedTokens: Int
    package let text: String
    /// Ids of the stored project memories that made it into the pack.
    package let memoryIDs: [String]
    /// The task state that replaced the raw transcript, when one was built.
    package let ledgerSummary: String?
    /// How the query plan was produced, when the optional local planner ran.
    /// `.fallback` stays visible in the pack instead of being hidden.
    package let planStatus: LocalQueryPlanStatus?
    /// The system instruction sent alongside this pack. Kept so the context
    /// viewer can show the whole payload, not only the evidence half.
    package let systemPrompt: String?
    /// Immutable language of the generated scaffolding, independent of later UI changes.
    package let language: AppLanguage
    package let detailedDrop: Bool

    package init(sections: [ContextSection], citations: [ContextCitation], unknowns: [String], manifest: ContextManifest, estimatedTokens: Int, text: String, memoryIDs: [String], ledgerSummary: String?, planStatus: LocalQueryPlanStatus?, systemPrompt: String?, language: AppLanguage = .russian, detailedDrop: Bool = true) {
        self.sections = sections
        self.citations = citations
        self.unknowns = unknowns
        self.manifest = manifest
        self.estimatedTokens = estimatedTokens
        self.text = text
        self.memoryIDs = memoryIDs
        self.ledgerSummary = ledgerSummary
        self.planStatus = planStatus
        self.systemPrompt = systemPrompt
        self.language = language
        self.detailedDrop = detailedDrop
    }

    /// The complete payload in assembly order: system instruction, then point
    /// context, then the user's request. `text` is only the wire half.
    package var auditText: String {
        guard let systemPrompt, !systemPrompt.isEmpty else { return text }
        return Self.join(system: systemPrompt, text: text, language: language)
    }

    /// - Input: generated system instruction, exact model text, captured language.
    /// - Output: the same wrapper for an embedded request and its saved copy.
    /// - What: leave literal user content, source files and project rules untouched.
    /// - Dependencies: AppLanguage.
    package static func join(system: String, text: String, language: AppLanguage) -> String {
        let title = language == .russian ? "Системная инструкция" : "System instruction"
        return "## \(title)\n\(system)\n\n\(text)"
    }
}

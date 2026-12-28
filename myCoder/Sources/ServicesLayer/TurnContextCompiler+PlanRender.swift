import Foundation

import MyCoderCore
import MyCoderStorage

extension TurnContextCompiler {
    // MARK: - Local plan

    /// Deterministic terms come first, then whatever the local planner added.
    /// The model can only widen the query; it can never remove a term the
    /// user's own words produced.
    /// - Input: `base` — ContextQueryPlan, `hint` — LocalQueryPlan?
    /// - Output: ContextQueryPlan
    /// - What: Deterministic terms come first, then whatever the local planner added. The model can only widen the query; it can never remove a term the user's own words produced.
    /// - Dependencies: `ContextQueryPlan`, `LocalQueryPlan`
    package static func merged(_ base: ContextQueryPlan, with hint: LocalQueryPlan?) -> ContextQueryPlan {
        guard let hint else { return base }
        var terms = base.terms
        for term in hint.terms where !terms.contains(term) { terms.append(term) }
        var symbols = base.symbols
        for symbol in hint.symbols where !symbols.contains(symbol) { symbols.append(symbol) }
        var files = base.files
        for file in hint.files where !files.contains(file) { files.append(file) }
        return ContextQueryPlan(
            terms: terms,
            symbols: symbols,
            files: files,
            lineNumbers: base.lineNumbers
        )
    }

    /// One visible line: which model planned the turn, and what it added.
    /// The fallback case names the reason, so a degraded turn is never
    /// presented as a planned one.
    /// - Input: `result` — LocalQueryPlanResult
    /// - Output: String
    /// - What: One visible line: which model planned the turn, and what it added. The fallback case names the reason, so a degraded turn is never presented as a planned one.
    /// - Dependencies: `LocalQueryPlanResult`
    package static func planTraceText(_ result: LocalQueryPlanResult, language: AppLanguage = .russian) -> String {
        let ru = language == .russian
        switch result.status {
        case .local(let model):
            let source = (ru ? "источник: " : "source: ") + model
            guard let plan = result.plan else { return source }
            var parts = [source, (ru ? "намерение: " : "intent: ") + plan.intent.rawValue]
            for (label, values) in [(ru ? "файлы" : "files", plan.files), (ru ? "символы" : "symbols", plan.symbols),
                                    (ru ? "термины" : "terms", plan.terms), (ru ? "теги памяти" : "memory tags", plan.memoryTags)]
                where !values.isEmpty {
                parts.append(label + ": " + values.joined(separator: ", "))
            }
            return parts.joined(separator: "; ")
        case .fallback(let reason):
            return ru ? "детерминированный план (локальный планировщик: \(reason))"
                : "Deterministic plan (local planner: \(reason))"
        }
    }

    // MARK: - Render

    /// Заголовок секции критериев приёмки: по нему приёмщик находит их в
    /// сохранённом аудите пака.
    package static let acceptanceSectionTitle = "Критерии приёмки"

    /// - Input: сохранённый аудит пака пользовательского хода.
    /// - Output: критерии приёмки из секции «Критерии приёмки» или [].
    /// - What: строки «- …» до следующего заголовка «## ».
    /// - Dependencies: `acceptanceSectionTitle`.
    package static func acceptanceCriteria(inAudit audit: String) -> [String] {
        let english = ContextPromptLabels.title(acceptanceSectionTitle, language: .english)
        guard let start = [acceptanceSectionTitle, english].compactMap({ audit.range(of: "## \($0)\n") })
            .min(by: { $0.lowerBound < $1.lowerBound }) else { return [] }
        var criteria: [String] = []
        for line in audit[start.upperBound...].components(separatedBy: "\n") {
            if line.hasPrefix("## ") { break }
            if line.hasPrefix("- ") { criteria.append(String(line.dropFirst(2))) }
        }
        return criteria
    }

    /// Короткий контракт: что уже прочитано хостом и когда читать самому.
    package static let contextContract = """
    Блоки кода ниже хост прочитал с диска перед этим ходом; номера строк реальные. \
    Не перечитывай включённые строки инструментами — читай только то, чего нет в блоках \
    или что перечислено в «Не вошло», и файлы, которые ты сам изменил в этом ходе. \
    Если в «Критериях приёмки» есть пункты, ответ принимается только при выполнении каждого.
    """

    /// - Input: секции, неизвестные источники, выброшенные источники, флаг подробностей.
    /// - Output: собранный текст контекста.
    /// - What: склеивает секции и отдельно описывает неизвестные и выброшенные.
    /// - Dependencies: `ContextSection`, `DroppedSource`.
    package static func render(sections: [ContextSection],
                       unknowns: [String],
                       dropped: [DroppedSource],
                       detailedDrop: Bool = true,
                       language: AppLanguage = .russian) -> String {
        let ru = language == .russian
        let title: (String) -> String = { ContextPromptLabels.title($0, language: language) }
        var parts: [String] = []
        var historyBody: String?
        // Контракт контекста для удалённой модели (оркестрация, 2026-12-15):
        // без него она не знала, что блоки кода — свежее чтение хоста с
        // реальными номерами строк, и по привычке перечитывала те же файлы.
        if sections.contains(where: { ContextDeduplication.filePath(in: $0) != nil || $0.title == AttachedFilePromptLogic.sectionTitle }) {
            parts.append("## " + title("Как читать этот контекст") + "\n" + (ru ? contextContract : ContextPromptLabels.contract))
        }
        // Все секции, кроме «История чата» и «Запрос», идут в исходном
        // порядке; история переносится ближе к концу — сразу перед
        // «Запрос» (директива 2026-11-14).
        for section in sections where section.title != "Запрос" && section.title != "История чата" {
            parts.append("## \(title(section.title))\n\(section.body)")
        }
        if !unknowns.isEmpty {
            parts.append("## \(title("Пробелы"))\n" + unknowns.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !dropped.isEmpty {
            if detailedDrop {
                parts.append("## \(title("Не вошло"))\n" + dropped.map { "- \($0.path) — \($0.reason)" }
                    .joined(separator: "\n"))
            } else {
                let description = ru ? "источников (полный список в манифесте)" : "sources (full list in manifest)"
                parts.append("## \(title("Не вошло"))\n- \(dropped.count) \(description)")
            }
        }
        if let history = sections.first(where: { $0.title == "История чата" }),
           !history.body.isEmpty {
            historyBody = history.body
        }
        if let historyBody {
            parts.append("## \(title("История чата"))\n\(historyBody)")
        }
        for section in sections where section.title == "Запрос" {
            parts.append("## \(title(section.title))\n\(section.body)")
        }
        return parts.joined(separator: "\n\n")
    }
}

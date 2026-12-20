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
    package static func planTraceText(_ result: LocalQueryPlanResult) -> String {
        switch result.status {
        case .local(let model):
            guard let plan = result.plan else { return "источник: \(model)" }
            var parts: [String] = [
                "источник: \(model)",
                "намерение: \(plan.intent.rawValue)"
            ]
            if !plan.files.isEmpty { parts.append("файлы: \(plan.files.joined(separator: ", "))") }
            if !plan.symbols.isEmpty { parts.append("символы: \(plan.symbols.joined(separator: ", "))") }
            if !plan.terms.isEmpty { parts.append("термины: \(plan.terms.joined(separator: ", "))") }
            if !plan.memoryTags.isEmpty { parts.append("теги памяти: \(plan.memoryTags.joined(separator: ", "))") }
            return parts.joined(separator: "; ")
        case .fallback(let reason):
            return "детерминированный план (локальный планировщик: \(reason))"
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
        guard let start = audit.range(of: "## \(acceptanceSectionTitle)\n") else { return [] }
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
                       detailedDrop: Bool = true) -> String {
        var parts: [String] = []
        var historyBody: String?
        // Контракт контекста для удалённой модели (оркестрация, 2026-12-15):
        // без него она не знала, что блоки кода — свежее чтение хоста с
        // реальными номерами строк, и по привычке перечитывала те же файлы.
        if sections.contains(where: { ContextDeduplication.filePath(in: $0) != nil || $0.title == AttachedFilePromptLogic.sectionTitle }) {
            parts.append("## Как читать этот контекст\n" + contextContract)
        }
        // Все секции, кроме «История чата» и «Запрос», идут в исходном
        // порядке; история переносится ближе к концу — сразу перед
        // «Запрос» (директива 2026-11-14).
        for section in sections where section.title != "Запрос" && section.title != "История чата" {
            parts.append("## \(section.title)\n\(section.body)")
        }
        if !unknowns.isEmpty {
            parts.append("## Пробелы\n" + unknowns.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !dropped.isEmpty {
            if detailedDrop {
                parts.append("## Не вошло\n" + dropped.map { "- \($0.path) — \($0.reason)" }
                    .joined(separator: "\n"))
            } else {
                parts.append("## Не вошло\n- \(dropped.count) источников (полный список в манифесте)")
            }
        }
        if let history = sections.first(where: { $0.title == "История чата" }),
           !history.body.isEmpty {
            historyBody = history.body
        }
        if let historyBody {
            parts.append("## История чата\n\(historyBody)")
        }
        for section in sections where section.title == "Запрос" {
            parts.append("## \(section.title)\n\(section.body)")
        }
        return parts.joined(separator: "\n\n")
    }
}

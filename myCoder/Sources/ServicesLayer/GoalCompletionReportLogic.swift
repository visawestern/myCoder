import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// One plan item's devil's-advocate quality assessment.
package struct GoalItemQuality: Equatable {
    package let title: String
    package let done: Bool
    /// Clamped to 0...100 by the parser.
    package let quality: Int
    package let defects: [String]

    package init(title: String, done: Bool, quality: Int, defects: [String]) {
        self.title = title
        self.done = done
        self.quality = quality
        self.defects = defects
    }
}

/// The orchestrator's completion report for a goal: every plan item scored.
package struct GoalCompletionReport: Equatable {
    package let items: [GoalItemQuality]

    package init(items: [GoalItemQuality]) {
        self.items = items
    }
}

/// Evaluation of a report against the plan: per-item acceptability plus the
/// list of items that must go back to work.
package struct GoalCompletionEvaluation: Equatable {
    package struct Row: Equatable {
        package let title: String
        package let blocked: Bool
        /// nil when the report did not assess this item at all.
        package let quality: Int?
        package let done: Bool
        package let defects: [String]
        package let acceptable: Bool

        package init(title: String, blocked: Bool, quality: Int? = nil, done: Bool, defects: [String], acceptable: Bool) {
            self.title = title
            self.blocked = blocked
            self.quality = quality
            self.done = done
            self.defects = defects
            self.acceptable = acceptable
        }
    }

    package let rows: [Row]
    /// True when every non-blocked item is done with quality above threshold.
    package let allAcceptable: Bool
    /// Deficient non-blocked items, in plan order: these reopen.
    package let reworkTitles: [String]

    package init(rows: [Row], allAcceptable: Bool, reworkTitles: [String]) {
        self.rows = rows
        self.allAcceptable = allAcceptable
        self.reworkTitles = reworkTitles
    }
}

/// Pure completion-report logic: parsing the internal model's JSON,
/// matching it to plan items, the >95 acceptance rule, and the chat texts.
package enum GoalCompletionReportLogic {

    /// Acceptable means strictly ABOVE this score (95 itself is not enough).
    package static let qualityThreshold = 95
    /// Rework cycles before the goal is paused honestly instead of looping.
    package static let maxAttempts = 5
    package static let maxItems = 100
    package static let maxDefectsPerItem = 5
    package static let maxDefectLength = 200
    package static let maxTitleLength = 300

    /// - Input: raw internal-model answer (JSON possibly wrapped in prose).
    /// - Output: the report, or nil when nothing usable was found.
    /// - What: reads the first balanced JSON object; unknown fields are
    ///   ignored, quality is clamped, defects are capped.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`.
    package static func parse(_ text: String) -> GoalCompletionReport? {
        guard let start = text.firstIndex(of: "{"),
              let (object, _) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: start),
              let data = object.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = json["items"] as? [Any]
        else { return nil }

        var items: [GoalItemQuality] = []
        for raw in rawItems {
            guard let dict = raw as? [String: Any],
                  let title = (dict["title"] as? String)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty
            else { continue }
            let done = dict["done"] as? Bool ?? false
            let quality = clampedQuality(dict["quality"])
            let defects = ((dict["defects"] as? [Any]) ?? [])
                .compactMap { $0 as? String }
                .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxDefectLength)) }
                .filter { !$0.isEmpty }
                .prefix(maxDefectsPerItem)
            items.append(GoalItemQuality(
                title: String(title.prefix(maxTitleLength)),
                done: done,
                quality: quality,
                defects: Array(defects)
            ))
            if items.count >= maxItems { break }
        }
        return items.isEmpty ? nil : GoalCompletionReport(items: items)
    }

    /// - Input: a raw quality value from JSON (number or numeric string).
    /// - Output: clamped 0...100 score; garbage is 0.
    /// - What: accepts NSNumber and Int/Double/string forms.
    /// - Dependencies: none.
    package static func clampedQuality(_ raw: Any?) -> Int {
        let value: Int
        if let number = raw as? NSNumber {
            value = number.intValue
        } else if let string = raw as? String, let parsed = Int(string.trimmingCharacters(in: .whitespaces)) {
            value = parsed
        } else {
            value = 0
        }
        return min(max(value, 0), 100)
    }

    /// - Input: the goal plan and the orchestrator report.
    /// - Output: per-item rows, overall acceptability, rework list.
    /// - What: matches report items to plan items by trimmed title, consuming
    ///   duplicates in order; an item is acceptable only when matched, done,
    ///   quality > threshold, and its subtasks are all done. Blocked items are
    ///   reported but never reopened; they do not block acceptance — unless
    ///   every item is blocked, which is never acceptable (F-GO-6).
    /// - Dependencies: `GoalItemQuality`, thresholds above.
    package static func evaluate(plan: [UserGoal.PlanItem], report: GoalCompletionReport) -> GoalCompletionEvaluation {
        var used = Set<Int>()
        var rows: [GoalCompletionEvaluation.Row] = []
        for item in plan {
            let key = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            var matched: GoalItemQuality? = nil
            for (index, candidate) in report.items.enumerated() where !used.contains(index) {
                if candidate.title.trimmingCharacters(in: .whitespacesAndNewlines) == key {
                    used.insert(index)
                    matched = candidate
                    break
                }
            }
            let blocked = item.status == .blocked
            // Подпункт-подзадача pending делает пункт неприемлемым, даже если
            // сам пункт помечен done (зеркально GoalPlanStatusLogic.isComplete).
            let subtasksDone = item.subtasks.allSatisfy { $0.status == .done }
            let acceptable = !blocked && subtasksDone && matched != nil && (matched?.done ?? false)
                && (matched?.quality ?? 0) > qualityThreshold
            rows.append(GoalCompletionEvaluation.Row(
                title: item.title,
                blocked: blocked,
                quality: matched?.quality,
                done: matched?.done ?? false,
                defects: matched?.defects ?? [],
                acceptable: acceptable
            ))
        }
        // Невакуумно (F-GO-6): план, где заблокированы все пункты, не может
        // быть «приемлемым» по allSatisfy на пустом списке.
        let nonBlocked = rows.filter { !$0.blocked }
        let allAcceptable = !nonBlocked.isEmpty && nonBlocked.allSatisfy { $0.acceptable }
        let reworkTitles = rows.filter { !$0.blocked && !$0.acceptable }.map(\.title)
        return GoalCompletionEvaluation(rows: rows, allAcceptable: allAcceptable, reworkTitles: reworkTitles)
    }

    /// - Input: one evaluation row.
    /// - Output: the plan note text for the item.
    /// - What: "качество N/100" plus capped defects, or the unassessed marker.
    /// - Dependencies: none.
    package static func note(for row: GoalCompletionEvaluation.Row) -> String {
        guard let quality = row.quality else { return "не оценено оркестратором" }
        var text = "качество \(quality)/100"
        if !row.defects.isEmpty {
            text += ": " + row.defects.prefix(3).joined(separator: "; ")
        }
        return String(text.prefix(300))
    }

    /// Применяет строки оценки к ТЕКУЩЕМУ плану по заголовкам (F-GO-4):
    /// план мог измениться, пока работала оценка, — конкурентные записи не
    /// теряются, заметки ложатся на пункты с теми же заголовками
    /// (дубли потребляются по порядку), исчезнувшие пункты пропускаются.
    /// - Input: актуальный план, строки оценки, флаг переоткрытия дефицитных.
    /// - Output: новый план с применёнными заметками/статусами.
    /// - What: чистая функция: свежий план читает вызывающий в `GoalStore.mutate`.
    /// - Dependencies: `note(for:)`.
    package static func applyingNotes(to plan: [UserGoal.PlanItem],
                              rows: [GoalCompletionEvaluation.Row],
                              reopenDeficient: Bool) -> [UserGoal.PlanItem] {
        var updated = plan
        var used = Set<Int>()
        for row in rows where !row.blocked {
            let key = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let index = updated.indices.first(where: { candidate in
                !used.contains(candidate)
                    && updated[candidate].title.trimmingCharacters(in: .whitespacesAndNewlines) == key
            }) else { continue }
            used.insert(index)
            if row.acceptable {
                if updated[index].note == nil {
                    updated[index].note = note(for: row)
                }
            } else {
                if reopenDeficient { updated[index].status = .todo }
                updated[index].note = note(for: row)
            }
        }
        return updated
    }

    /// - Input: goal title, evaluation, attempts-exhausted flag.
    /// - Output: the chat system message (announcement + per-item report).
    /// - What: ✅/❌/⏸ lines per item; footer states acceptance, rework or
    ///   exhausted attempts. Blocked items never count as accepted work.
    /// - Dependencies: `GoalCompletionEvaluation`.
    package static func formatReport(goalTitle: String,
                             evaluation: GoalCompletionEvaluation,
                             exhausted: Bool) -> String {
        var lines = [
            "🧭 Оркестратор считает работу оконченной.",
            "Сводный отчёт по цели «\(goalTitle)» (адвокат дьявола, порог >\(qualityThreshold)/100):",
        ]
        for row in evaluation.rows {
            if row.blocked {
                lines.append("⏸ \(row.title) — заблокировано")
            } else if row.acceptable, let quality = row.quality {
                lines.append("✅ \(row.title) — \(quality)/100")
            } else if let quality = row.quality {
                let defects = row.defects.prefix(3).joined(separator: "; ")
                lines.append(defects.isEmpty
                    ? "❌ \(row.title) — \(quality)/100"
                    : "❌ \(row.title) — \(quality)/100: \(defects)")
            } else {
                lines.append("❌ \(row.title) — не оценено оркестратором")
            }
        }
        let hasBlocked = evaluation.rows.contains { $0.blocked }
        if exhausted {
            lines.append("Итог: лимит попыток (\(maxAttempts)) исчерпан — пункты ниже \(qualityThreshold)/100 исправить не удалось, цель поставлена на паузу.")
        } else if evaluation.allAcceptable {
            lines.append(hasBlocked
                ? "Итог: все активные пункты выше \(qualityThreshold)/100 — качество принято; заблокированные требуют вашего вмешательства."
                : "Итог: все пункты выше \(qualityThreshold)/100 — качество принято.")
        } else {
            lines.append("Итог: есть пункты с качеством ≤\(qualityThreshold)/100 — отправляю на исправление.")
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: none.
    /// - Output: причина паузы для стора цели.
    /// - What: честный текст исчерпания попыток исправления ниже порога.
    /// - Dependencies: `qualityThreshold`, `maxAttempts`.
    package static func exhaustedErrorText() -> String {
        "качество ниже \(qualityThreshold)/100 после \(maxAttempts) попыток исправления"
    }

    /// - Input: none.
    /// - Output: честная причина паузы, когда оценку выполнить не удалось
    ///   (внутренняя модель недоступна или ответ не разобран).
    /// - What: цель без оценки не закрывается как выполненная (F-GO-5).
    /// - Dependencies: none.
    package static func assessmentUnavailableText() -> String {
        "оценка завершения недоступна: внутренняя модель не ответила или ответ не разобран"
    }

    /// - Input: none.
    /// - Output: полное сообщение в чат при недоступной оценке: причина
    ///   паузы + что проверить (пишется пользователю, не модели).
    /// - What: компоновка живёт в сервисе, чтобы вьюхи не держали
    ///   захардкоженных строк (lint ui-hardcoded-cyrillic).
    /// - Dependencies: `assessmentUnavailableText()`.
    package static func assessmentPausedNote() -> String {
        "⚠️ " + assessmentUnavailableText()
            + ". Цель поставлена на паузу — проверьте внутреннюю модель в настройках провайдеров."
    }

    /// - Input: the evaluation.
    /// - Output: the auto-continue prompt sent back into the main model.
    /// - What: lists every deficient item with its defects; words without
    ///   work are explicitly not accepted.
    /// - Dependencies: `GoalCompletionEvaluation`.
    package static func reworkPrompt(evaluation: GoalCompletionEvaluation) -> String {
        var lines = ["Исправь пункты плана с качеством ниже \(qualityThreshold)/100 (оценка адвоката дьявола):"]
        for row in evaluation.rows where !row.blocked && !row.acceptable {
            let score = row.quality.map { "\($0)/100" } ?? "не оценено"
            let defects = row.defects.isEmpty ? "" : ": " + row.defects.joined(separator: "; ")
            lines.append("- \(row.title) (\(score))\(defects)")
        }
        lines.append("Эти пункты переоткрыты в плане (статус todo). Закрой каждый реальной работой и обнови прогресс; отчёт словами без работы не принимается.")
        return lines.joined(separator: "\n")
    }
}

/// Per-goal counter of completion rework cycles, so the fix-loop is bounded
/// instead of spinning forever on a stubborn item.
/// Счётчики под `Mutex` (книга, п. 4.2): класс `Sendable`.
package final class GoalCompletionAttemptStore: Sendable {
    package static let shared = GoalCompletionAttemptStore()

    private let counts = Mutex<[UUID: Int]>([:])

    /// - Input: goal id.
    /// - Output: the attempt number after incrementing (1-based).
    /// - What: thread-safe increment.
    /// - Dependencies: `Mutex`.
    package func increment(_ goalID: UUID) -> Int {
        counts.withLock { counts in
            let next = (counts[goalID] ?? 0) + 1
            counts[goalID] = next
            return next
        }
    }

    /// - Input: goal id.
    /// - Output: none.
    /// - What: clears the counter (goal accepted or removed).
    /// - Dependencies: `Mutex`.
    package func reset(_ goalID: UUID) {
        counts.withLock { _ = $0.removeValue(forKey: goalID) }
    }

    /// - Input: goal id.
    /// - Output: attempts so far (0 when none).
    /// - What: read-only peek for tests/diagnostics.
    /// - Dependencies: `Mutex`.
    package func peek(_ goalID: UUID) -> Int {
        counts.withLock { $0[goalID] ?? 0 }
    }
}

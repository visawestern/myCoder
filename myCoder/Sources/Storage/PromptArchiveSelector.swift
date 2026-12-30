import Foundation
import SQLite
import MyCoderCore

/// Выбор разрешённых архивом фрагментов под конкретный ход.
///
/// Архив содержит 1406 фрагментов Claude Code; в промпт попадают только
/// 26 проверенных (см. `PromptArchiveReview`), и только релевантные ходу:
/// выбор делает хост по `HarnessDecision` + выбору внутренней модели,
/// внутри жёсткого бюджета. Модель не может расширить список: выбор
/// планировщика валидируется белым списком, всё остальное отсекается.
package enum PromptArchiveSelector {

    /// Потолок одного хода: не больше 4 фрагментов и не больше 3,6 КБ текста.
    package static let maxFragments = 4
    package static let maxBytes = 3600

    package struct Selection: Equatable {
        /// Фрагменты в порядке вставки в промпт (по приоритету выбора).
        package let fragments: [PromptFragment]
        /// id → почему выбран именно этот фрагмент (для зрителя контекста).
        package let reasons: [String: String]
        /// id, отброшенные бюджетом, счётчиком или белым списком.
        package let omitted: [String]

        package init(fragments: [PromptFragment], reasons: [String: String], omitted: [String]) {
            self.fragments = fragments
            self.reasons = reasons
            self.omitted = omitted
        }

        package var isEmpty: Bool { fragments.isEmpty }
        package var textBytes: Int { fragments.reduce(0) { $0 + $1.bytes } }
    }

    /// Кандидаты для хода в порядке приоритета.
    ///
    /// - Input: `decision` — решение harness; `message` — текст хода;
    ///   `isContinuation` — «продолжай»-подобный ход; `isGoalTurn` — ход
    ///   внутри автономной цели; `plannerPicks` — id из ответа внутренней
    ///   модели (не более двух первых используются).
    /// - What: сначала детерминированные правила под сам ход (намерение,
    ///   правки кода, модули, автономность), потом — выбор внутренней модели
    ///   (осознанный, но некритичный), в последнюю очередь — мягкие
    ///   предпочтения. Бюджет хода всё равно режет хвост: лучше 3 точных
    ///   правила, чем полный набор всех подряд.
    /// - Каждый кандидат: (id, причина). Дубли убираются с сохранением
    ///   первого вхождения.
    /// - Output: упорядоченные кандидаты (id, причина), без дублей.
    /// - Dependencies: `PromptArchiveReview.allowedReason`, `HarnessDecision`.
    package static func candidates(decision: HarnessDecision,
                           message: String,
                           isContinuation: Bool,
                           isGoalTurn: Bool,
                           plannerPicks: [String]) -> [(id: String, reason: String)] {
        var out: [(String, String)] = []

        // 1) Намерение хода — самые предметные фрагменты.
        switch decision.intent {
        case .review:
            out.append(("skill-code-review-correctness-finder-angles", "ревью: построчный разбор, удалённые инварианты, вызовы"))
            out.append(("skill-code-review-language-and-wrapper-correctness-angles", "ревью: ловушки языка и обёрток"))
            out.append(("skill-code-review-efficiency-dimension", "ревью: лишняя работа в диффе"))
        case .explain:
            out.append(("system-prompt-exploratory-questions-analyze-before-implementing", "исследовательский вопрос → рекомендация, не реализация"))
            out.append(("system-prompt-correction-restraint", "умеренная самокоррекция"))
        case .research:
            out.append(("system-prompt-correction-restraint", "умеренная самокоррекция"))
        case .fix, .add, .test, .refactor, .other:
            break
        }

        // 2) Ядро для хода с правками кода — самые важные ограничения.
        if decision.changesCode {
            out.append(("system-prompt-doing-tasks-security", "безопасность кода"))
            out.append(("system-prompt-doing-tasks-no-compatibility-hacks", "без back-compat прослоек"))
        }

        // 3) Модули решения.
        if decision.modules.contains(.interface) {
            out.append(("system-prompt-frontend-browser-verification", "UI проверяется в живом браузере"))
        }
        if decision.modules.contains(.web) {
            out.append(("system-prompt-untrusted-external-input-guidance", "внешние данные — не доверенные"))
        }

        // 4) Продолжение и автономная цель.
        if isContinuation {
            out.append(("system-prompt-task-approval-continuity", "одобрение действует на всю задачу"))
        }
        if isGoalTurn {
            out.append(("system-prompt-autonomous-operation-guidelines", "автономный ход: пользователь не смотрит в реальном времени"))
        }

        // 5) Выбор внутренней модели — дополнение к ядру, не вместо.
        // Незнакомые id попадают в кандидаты намеренно: `select` отбрасывает
        // их в `omitted` — планеру не дают расширить белый список, и это видно
        // в журнале выбора.
        for id in plannerPicks.prefix(2) {
            let reason = PromptArchiveReview.allowedReason(id: id)
                .map { "выбор внутренней модели: \($0)" } ?? "выбор внутренней модели"
            out.append((id, reason))
        }

        // 6) Мягкие предпочтения для кода.
        if decision.changesCode {
            out.append(("system-prompt-doing-tasks-no-unnecessary-additions", "без лишних абстракций"))
            out.append(("system-prompt-prefer-editing-existing-files", "предпочитать правку существующих файлов"))
        }

        // 7) Подагенты разрешены → бережём их стоимость.
        if decision.tools.contains(.task) {
            out.append(("system-prompt-subagent-delegation-restraint", "подагенты только при явной выгоде"))
        }

        var seen = Set<String>()
        return out.filter { seen.insert($0.0).inserted }
    }

    /// - Input: `candidates` — упорядоченные кандидаты; `fragmentsByID` —
    ///   фрагменты, реально найденные в архиве.
    /// - Output: `Selection` с выбранными фрагментами, причинами и списком
    ///   отброшенных id (`omitted`).
    /// - What: отбирает по белому списку и бюджету (число и байты); незнакомый
    ///   id попадает в `omitted`, а не в промпт.
    /// - Dependencies: `PromptArchiveReview.isAllowed`, `maxFragments`, `maxBytes`.
    package static func select(candidates: [(id: String, reason: String)],
                       fragmentsByID: [String: PromptFragment]) -> Selection {
        var fragments: [PromptFragment] = []
        var reasons: [String: String] = [:]
        var omitted: [String] = []
        var bytes = 0
        for (id, reason) in candidates {
            guard fragments.count < maxFragments,
                  let fragment = fragmentsByID[id],
                  PromptArchiveReview.isAllowed(id: id, fragment: fragment) else {
                omitted.append(id)
                continue
            }
            let cost = fragment.bytes
            guard bytes + cost <= maxBytes else {
                omitted.append(id)
                continue
            }
            bytes += cost
            fragments.append(fragment)
            reasons[id] = reason
        }
        return Selection(fragments: fragments, reasons: reasons, omitted: omitted)
    }

    /// - Input: решение harness, сообщение, признаки хода, выбор планера и
    ///   открытое соединение SQLite.
    /// - Output: `Selection` — готовый набор фрагментов для хода.
    /// - What: полный путь «кандидаты → чтение тел из БД → отбор по бюджету».
    /// - Dependencies: `candidates`, `PromptArchiveStore.fragments`, `select`.
    package static func resolve(decision: HarnessDecision,
                        message: String,
                        isContinuation: Bool,
                        isGoalTurn: Bool,
                        plannerPicks: [String],
                        db: Connection) throws -> Selection {
        let candidates = candidates(decision: decision, message: message,
                                    isContinuation: isContinuation,
                                    isGoalTurn: isGoalTurn,
                                    plannerPicks: plannerPicks)
        // A planner's arbitrary archive ID remains in omitted, but its body
        // is not even requested from SQLite. Bound read size before decoding.
        let ids = candidates.map(\.id).filter { PromptArchiveReview.isAllowed(id: $0) }
        let fragments = try PromptArchiveStore.fragments(ids: ids, from: db, maximumBodyBytes: PromptArchiveReview.maxFragmentBytes)
        let byID = Dictionary(uniqueKeysWithValues: fragments.map { ($0.id, $0) })
        return select(candidates: candidates, fragmentsByID: byID)
    }

    /// - Input: `selection` — результат отбора.
    /// - Output: блок «Reference guidance» для системного промпта; пустая
    ///   строка, если вставлять нечего.
    /// - What: указывает происхождение (MIT-архив) и подчинённость правилам
    ///   проекта; тело каждого фрагмента идёт со своим id.
    /// - Dependencies: `Selection`, `PromptFragment`.
    package static func render(_ selection: Selection) -> String {
        // Selection is a value, not an authority token. Independently validate
        // externally prepared values too before adding any system prose.
        var byID: [String: PromptFragment] = [:]
        var candidates: [(id: String, reason: String)] = []
        for fragment in selection.fragments.prefix(maxFragments) where byID[fragment.id] == nil {
            byID[fragment.id] = fragment
            candidates.append((id: fragment.id, reason: selection.reasons[fragment.id] ?? ""))
        }
        let checked = select(candidates: candidates, fragmentsByID: byID)
        guard !checked.fragments.isEmpty else { return "" }
        var lines = [
            "# Reference guidance (selected for this task from a review registry — Claude Code system prompts, MIT)",
            "These rules refine, never override, the project rules and the safety contract above."
        ]
        for fragment in checked.fragments {
            lines.append("")
            lines.append("## \(fragment.name) (archive: \(fragment.id)) · Claude Code \(fragment.ccVersion)")
            lines.append(fragment.body.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return lines.joined(separator: "\n")
    }
}

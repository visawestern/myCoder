import Foundation

import MyCoderCore
import MyCoderStorage
/// Переводит todo-чеклист модели в план цели (ЦЕЛЬ) и обратно.
///
/// Вход: элементы `todos.json` в том виде, в каком их пишут `todo_write`,
/// `task_create` и `task_update` (`content`, `status`), либо шаги плана цели.
/// Выход: шаги `UserGoal.PlanItem` в исходном порядке (пустые пропускаются)
/// либо элементы todo-чеклиста.
/// Зависимости: `UserGoal.PlanItem`, `StepStatus` (вариант из шагов панели).
///
/// Причина: `goal.plan` заполнялся только автономным раннером, а обычный
/// чат строил чеклист через todo-инструменты. Панель цели читает
/// `goal.plan`, поэтому показывала «Нет шагов» при готовом чеклисте и теряла
/// его после перезапуска (жалоба владельца 2026-11-13).
///
/// С 2026-12-09 синхронизация двусторонняя и не разрушающая: merge никогда
/// не выбрасывает пункты плана цели, которых нет в свежем чеклисте (план
/// оркестратора и ленивые подпланы иначе стирались очередным todo_write), а
/// проекция возвращает итоговый план в чат, чтобы панель чата и панель цели
/// не расходились.
package enum GoalPlanSyncLogic {

    // MARK: - Todo → план

    /// План из сырых todo-элементов.
    ///
    /// - Input: `items` — словари с `content` и необязательным `status`.
    /// - Output: шаги плана; элемент без непустого `content` пропускается.
    /// - What: сохраняет исходный порядок, пустые заголовки отбрасываются.
    /// - Dependencies: none (pure function).
    package static func planItems(fromTodoItems items: [[String: Any]]) -> [UserGoal.PlanItem] {
        items.compactMap { item in
            guard let raw = item["content"] as? String else { return nil }
            let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            return UserGoal.PlanItem(
                title: title,
                status: planStatus(fromTodoStatus: item["status"] as? String),
                note: nil
            )
        }
    }

    /// План из уже собранных шагов панели (SSE-путь `todowrite`).
    ///
    /// - Input: `steps` — шаги правой панели.
    /// - Output: шаги плана в том же порядке.
    /// - What: заголовок обрезается; пустой шаг пропускается.
    /// - Dependencies: `TaskStep`, `StepStatus`.
    package static func planItems(fromSteps steps: [TaskStep]) -> [UserGoal.PlanItem] {
        steps.compactMap { step in
            let title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            return UserGoal.PlanItem(
                title: title,
                status: planStatus(fromStepStatus: step.status),
                note: nil
            )
        }
    }

    // MARK: - Слияние

    /// Ключ сопоставления заголовков: без регистра и лишних пробелов.
    ///
    /// - Input: заголовок шага.
    /// - Output: нормализованная строка (trim, lower, схлопнутые пробелы).
    /// - What: один и тот же шаг из todo и из плана цели может отличаться
    ///   регистром или пробелами — это не разные шаги.
    /// - Dependencies: нет (чистая функция).
    package static func normalizedTitle(_ title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Вес статуса для монотонного слияния.
    ///
    /// - Input: статус шага плана.
    /// - Output: 0 todo, 1 blocked, 2 inProgress, 3 done.
    /// - What: прогресс не откатывается: подтверждённый done не становится
    ///   todo от устаревшего чеклиста, и наоборот.
    /// - Dependencies: нет (чистая функция).
    package static func precedence(of status: UserGoal.PlanItem.Status) -> Int {
        switch status {
        case .todo: return 0
        case .blocked: return 1
        case .inProgress: return 2
        case .done: return 3
        }
    }

    /// Более продвинутый из двух статусов.
    ///
    /// - Input: два статуса.
    /// - Output: статус с большим весом (при равенстве — `a`).
    /// - What: операция идемпотентна и коммутативна по весу.
    /// - Dependencies: `precedence`.
    package static func stronger(_ a: UserGoal.PlanItem.Status,
                         _ b: UserGoal.PlanItem.Status) -> UserGoal.PlanItem.Status {
        precedence(of: a) >= precedence(of: b) ? a : b
    }

    /// Неразрушающее слияние плана цели с синхронизированным плоским планом.
    ///
    /// Вход: `existing` — текущий план цели (может нести подшаги);
    /// `synced` — плоский план из todo-модели.
    /// Выход: пункты `existing` в их порядке (статусы обновлены по совпадению
    /// заголовка, для дубликатов — по порядку вхождения) плюс новые пункты
    /// `synced`, которых в `existing` не было, в конце.
    /// Что делает: ничего не выбрасывает из плана цели; подшаги сохраняются
    /// и тоже сопоставляются по заголовку. Операция идемпотентна:
    /// `merged(merged(x, y), y) == merged(x, y)`.
    /// Зависимости: `normalizedTitle` (чистая функция).
    package static func merged(existing: [UserGoal.PlanItem],
                       synced: [UserGoal.PlanItem]) -> [UserGoal.PlanItem] {
        guard !synced.isEmpty else { return existing }
        var used = Array(repeating: false, count: synced.count)

        /// Забирает первый неиспользованный synced-пункт с тем же заголовком.
        /// - Input: `title` — String
        /// - Output: UserGoal.PlanItem?
        /// - What: Забирает первый неиспользованный synced-пункт с тем же заголовком.
        /// - Dependencies: `UserGoal`, `PlanItem`
        func takeMatch(_ title: String) -> UserGoal.PlanItem? {
            let key = normalizedTitle(title)
            guard !key.isEmpty else { return nil }
            for index in synced.indices where !used[index]
                && normalizedTitle(synced[index].title) == key {
                used[index] = true
                return synced[index]
            }
            return nil
        }

        var result = existing.map { item -> UserGoal.PlanItem in
            var copy = item
            if let match = takeMatch(copy.title) {
                copy.status = stronger(copy.status, match.status)
                if let note = match.note, !note.isEmpty { copy.note = note }
            }
            copy.subtasks = item.subtasks.map { sub in
                var subCopy = sub
                if let match = takeMatch(sub.title) {
                    subCopy.status = stronger(subCopy.status, match.status)
                    if let note = match.note, !note.isEmpty { subCopy.note = note }
                }
                return subCopy
            }
            return copy
        }
        for index in synced.indices where !used[index] {
            result.append(synced[index])
        }
        return result
    }

    // MARK: - План → todo

    /// Обратная проекция: план цели → элементы todo-чеклиста.
    ///
    /// - Input: `plan` — план цели; `existing` — текущие элементы
    ///   `todos.json` (могут нести id, priority и другие поля).
    /// - Output: элементы в порядке плана: `content` = заголовок,
    ///   `status` = todo-словарь; чужие поля существующей записи с тем же
    ///   заголовком сохраняются, отсутствующие элементы получают числовой id.
    /// - What: состав и порядок задаёт план цели; элементы вне плана
    ///   отбрасываются (это и есть устранение рассинхрона).
    /// - Dependencies: `normalizedTitle`, `todoStatus` (чистая функция).
    package static func todoItems(from plan: [UserGoal.PlanItem],
                          existing: [[String: Any]]) -> [[String: Any]] {
        var pending: [String: [[String: Any]]] = [:]
        for item in existing {
            guard let content = item["content"] as? String else { continue }
            pending[normalizedTitle(content), default: []].append(item)
        }
        var result: [[String: Any]] = []
        for (index, step) in plan.enumerated() {
            let key = normalizedTitle(step.title)
            var entry: [String: Any]
            if var queue = pending[key], !queue.isEmpty {
                entry = queue.removeFirst()
                pending[key] = queue
            } else {
                entry = ["id": "\(index + 1)"]
            }
            entry["content"] = step.title
            entry["status"] = todoStatus(from: step.status)
            result.append(entry)
        }
        return result
    }

    /// План цели → шаги правой панели чата.
    ///
    /// - Input: `plan` — план цели (иерархия; в панель идут top-level пункты).
    /// - Output: шаги панели в порядке плана.
    /// - What: подшаги остаются внутри плана цели и не разворачиваются в
    ///   отдельные строки чата (в панели нет иерархии).
    /// - Dependencies: `stepStatus` (чистая функция).
    package static func steps(from plan: [UserGoal.PlanItem]) -> [TaskStep] {
        plan.map { TaskStep(title: $0.title, status: stepStatus(from: $0.status)) }
    }

    /// Статус шага плана → статус шага панели.
    ///
    /// - Input: статус `UserGoal.PlanItem`.
    /// - Output: `.completed` / `.inProgress` / `.waiting`.
    /// - What: blocked в панели изображается ожиданием.
    /// - Dependencies: нет (чистая функция).
    package static func stepStatus(from status: UserGoal.PlanItem.Status) -> StepStatus {
        switch status {
        case .done: return .completed
        case .inProgress: return .inProgress
        case .todo, .blocked: return .waiting
        }
    }

    /// Статус плана → статус todo-словаря.
    ///
    /// - Input: статус шага плана.
    /// - Output: `completed` / `in_progress` / `pending`.
    /// - What: blocked в todo-словаре не существует — остаётся `pending`.
    /// - Dependencies: нет (чистая функция).
    package static func todoStatus(from status: UserGoal.PlanItem.Status) -> String {
        switch status {
        case .done: return "completed"
        case .inProgress: return "in_progress"
        case .todo, .blocked: return "pending"
        }
    }

    // MARK: - Статусы

    /// Статус todo-элемента → статус шага плана.
    ///
    /// Вход: `raw` — `pending`/`in_progress`/`completed`/`cancelled`/… или nil.
    /// Выход: `.done` для completed/done, `.inProgress` для running/
    /// in_progress, `.blocked` для cancelled/failed/blocked, иначе `.todo`.
    /// Зависимости: нет (чистая функция).
    /// - Input: `raw` — String?
    /// - Output: UserGoal.PlanItem.Status
    /// - What: Статус todo-элемента → статус шага плана.
    /// - Dependencies: `UserGoal`, `PlanItem`, `Status`
    package static func planStatus(fromTodoStatus raw: String?) -> UserGoal.PlanItem.Status {
        switch (raw ?? "pending").lowercased() {
        case "completed", "complete", "done":
            return .done
        case "running", "in_progress", "in-progress", "inprogress", "active":
            return .inProgress
        case "cancelled", "canceled", "failed", "blocked", "skipped":
            return .blocked
        default:
            return .todo
        }
    }

    /// Статус шага панели → статус шага плана.
    ///
    /// Вход: `status` — `.completed`/`.inProgress`/`.waiting`.
    /// Выход: соответствующий статус плана.
    /// Зависимости: `StepStatus`.
    /// - Input: `status` — StepStatus
    /// - Output: UserGoal.PlanItem.Status
    /// - What: Статус шага панели → статус шага плана.
    /// - Dependencies: `StepStatus`, `UserGoal`, `PlanItem`, `Status`
    package static func planStatus(fromStepStatus status: StepStatus) -> UserGoal.PlanItem.Status {
        switch status {
        case .completed: return .done
        case .inProgress: return .inProgress
        case .waiting: return .todo
        }
    }
}

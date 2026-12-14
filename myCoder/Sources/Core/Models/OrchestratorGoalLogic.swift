import Foundation

/// Как оркестратор получает цель (директива владельца 2026-12-05,
/// уточнена owner report 2026-12-07).
///
/// Раньше в оркестраторе цель ставилась САМА на каждое задание — пользователь
/// видел цель и план, которых не задавал, а цикл продолжений крутился по
/// самодельному плану. Теперь авто-создание — только по явному запросу
/// цели в тексте задания (`explicitGoalIntent`); обычные задания цель не
/// плодят. Явно поставленная пользователем цель всегда важнее — тогда
/// оркестратор ведёт её, а не выдумывает свою. План цели декомпозируется
/// внутренней моделью, но разбирается и ограничивается здесь,
/// детерминированно: текст модели — не доверенный ввод.
package enum OrchestratorGoalLogic {

    package static let maxTitleLength = 120
    package static let maxPlanSteps = 12
    package static let maxStepLength = 200

    /// - Input: `mode` — режим контекста; `hasActiveGoal` — есть ли уже
    ///   активная цель в области чата; `request` — текст запроса.
    /// - Output: true, когда оркестратору нужно создать цель самому.
    /// - What: только оркестратор, только без активной цели и только когда
    ///   пользователь явно попросил цель в тексте задания. Обычное задание
    ///   цель не создаёт (owner report 2026-12-07).
    /// - Dependencies: `ContextMode`, `explicitGoalIntent`.
    package static func shouldAutoCreate(mode: ContextMode, hasActiveGoal: Bool, request: String) -> Bool {
        guard mode == .orchestrator, !hasActiveGoal else { return false }
        return explicitGoalIntent(in: request)
    }

    /// Явный запрос цели в тексте задания.
    ///
    /// - Input: `request` — текст запроса пользователя.
    /// - Output: true при маркере цели (`/goal`, «цель:», «поставь цель»…).
    /// - What: регистронезависимый поиск маркеров RU/EN; обычное задание
    ///   без маркера целью не считается.
    /// - Dependencies: нет.
    package static func explicitGoalIntent(in request: String) -> Bool {
        let lower = request.lowercased()
        let markers = [
            "/goal", "цель:", "поставь цель", "создай цель", "создать цель",
            "нужна цель", "моя цель",
            "goal:", "set a goal", "create a goal", "my goal is",
        ]
        return markers.contains { lower.contains($0) }
    }

    /// - Input: `mode` — режим контекста; `hasActiveGoal` — есть ли активная
    ///   цель в области чата; `activePlanIsEmpty` — пуст ли её план;
    ///   `request` — текст запроса.
    /// - Output: true, когда оркестратору нужно достроить план цели.
    /// - What: пустой план активной цели означал бы «готово», поэтому в
    ///   оркестраторе он восстанавливается из декомпозиции задачи (owner
    ///   report 2026-12-06: панель показывала «план пуст» при живой цели).
    ///   Заголовок и состояние цели не трогаются.
    /// - Dependencies: `ContextMode`.
    package static func shouldHealPlan(mode: ContextMode,
                               hasActiveGoal: Bool,
                               activePlanIsEmpty: Bool,
                               request: String) -> Bool {
        guard mode == .orchestrator, hasActiveGoal, activePlanIsEmpty else { return false }
        return !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// - Input: `request` — исходный запрос пользователя.
    /// - Output: однострочный заголовок цели, обрезанный до 120 символов.
    /// - What: схлопывает пробелы и переводы строк; обрезка добавляет «…».
    /// - Dependencies: `maxTitleLength`.
    package static func title(for request: String) -> String {
        let collapsed = request
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxTitleLength else { return collapsed }
        return String(collapsed.prefix(maxTitleLength - 1)) + "…"
    }

    /// - Input: `text` — ответ внутренней модели (JSON или текст вокруг него).
    /// - Output: список шагов плана: обрезанные непустые строки, не более 12.
    /// - What: извлекает первый сбалансированный JSON-объект и читает массив
    ///   `steps`; нераспарсенный ответ даёт пустой список, а не выдуманные
    ///   шаги. Нестроковые элементы отбрасываются.
    /// - Dependencies: `WebToolProtocolEmulator.balancedJSONObject`,
    ///   `maxPlanSteps`, `maxStepLength`.
    package static func parseSteps(from text: String) -> [String] {
        guard let start = text.firstIndex(of: "{"),
              let (object, _) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: start),
              let data = object.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawSteps = json["steps"] as? [Any] else { return [] }
        var steps: [String] = []
        for raw in rawSteps {
            guard let value = raw as? String else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            steps.append(String(trimmed.prefix(maxStepLength)))
            if steps.count == maxPlanSteps { break }
        }
        return steps
    }

    /// - Input: `steps` — шаги от внутренней модели; `fallbackRequest` —
    ///   исходный запрос для честного плана из одного пункта.
    /// - Output: пункты плана цели в статусе `todo`.
    /// - What: пустой или нераспарсенный список шагов НЕ превращается в пустой
    ///   план (пустой план считался бы «выполненным» и остановил бы цикл):
    ///   создаётся один пункт с самой задачей.
    /// - Dependencies: `UserGoal.PlanItem`, `maxStepLength`.
    package static func plan(from steps: [String], fallbackRequest: String) -> [UserGoal.PlanItem] {
        if steps.isEmpty {
            let single = title(for: fallbackRequest)
            guard !single.isEmpty else { return [] }
            return [UserGoal.PlanItem(title: String(single.prefix(maxStepLength)),
                                      status: .todo, note: nil)]
        }
        return steps.map { UserGoal.PlanItem(title: $0, status: .todo, note: nil) }
    }
}

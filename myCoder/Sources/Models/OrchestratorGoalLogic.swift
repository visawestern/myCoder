import Foundation

/// Как оркестратор получает цель (директива владельца 2026-12-05).
///
/// В режиме оркестратора внутренняя модель САМА ставит цель для внешней
/// модели: пользователь не обязан вызывать `/goal`. Явно поставленная
/// пользователем цель всегда важнее — тогда оркестратор ведёт её, а не
/// выдумывает свою. План цели декомпозируется внутренней моделью, но
/// разбирается и ограничивается здесь, детерминированно: текст модели — не
/// доверенный ввод.
enum OrchestratorGoalLogic {

    static let maxTitleLength = 120
    static let maxPlanSteps = 12
    static let maxStepLength = 200

    /// - Input: `mode` — режим контекста; `hasActiveGoal` — есть ли уже
    ///   активная цель в области чата; `request` — текст запроса.
    /// - Output: true, когда оркестратору нужно создать цель самому.
    /// - What: только оркестратор, только без активной цели и только при
    ///   непустой задаче. Явная цель пользователя не перезаписывается.
    /// - Dependencies: `ContextMode`.
    static func shouldAutoCreate(mode: ContextMode, hasActiveGoal: Bool, request: String) -> Bool {
        guard mode == .orchestrator, !hasActiveGoal else { return false }
        return !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
    static func shouldHealPlan(mode: ContextMode,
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
    static func title(for request: String) -> String {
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
    static func parseSteps(from text: String) -> [String] {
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
    static func plan(from steps: [String], fallbackRequest: String) -> [UserGoal.PlanItem] {
        if steps.isEmpty {
            let single = title(for: fallbackRequest)
            guard !single.isEmpty else { return [] }
            return [UserGoal.PlanItem(title: String(single.prefix(maxStepLength)),
                                      status: .todo, note: nil)]
        }
        return steps.map { UserGoal.PlanItem(title: $0, status: .todo, note: nil) }
    }
}

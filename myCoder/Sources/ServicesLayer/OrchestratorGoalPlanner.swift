import Foundation

import MyCoderCore
import MyCoderStorage
/// Постановка цели оркестратором через внутреннюю модель.
///
/// В режиме оркестратора цель для внешней модели ставит сама внутренняя
/// модель из текста задачи пользователя: она кратко декомпозирует задачу в
/// шаги и возвращает JSON. Разбор шагов (`OrchestratorGoalLogic.parseSteps`)
/// ограничен и защищён от мусора; неудача транспорта или нераспарсенный
/// ответ дают честный план из одного пункта — пустой план, который значил бы
/// «готово», никогда не создаётся.
package enum OrchestratorGoalPlanner {

    /// Порт внутренней модели; nil — боевой `InternalModelRunner`.
    package typealias Completer = ([DirectChatMessage]) async throws -> String

    /// - Input: `request` — задача пользователя; `language` — язык интерфейса;
    ///   `complete` — шов внутренней модели (тесты подменяют его).
    /// - Output: шаги плана (`todo`), непустой для непустой задачи.
    /// - What: спрашивает у внутренней модели декомпозицию задачи в JSON-
    ///   список шагов; `title` берётся из ответа модели, если есть, иначе
    ///   из исходного запроса.
    /// - Dependencies: `OrchestratorGoalLogic`, `InternalModelRunner.complete`.
    package static func planSteps(request: String,
                          language: AppLanguage,
                          complete: Completer? = nil) async -> [UserGoal.PlanItem] {
        let system: String
        let user: String
        if language == .russian {
            system = "Ты — оркестратор приложения myCoder. Разбей задачу на атомарные шаги, "
                + "каждый проверяемо завершаемый. Отвечай ТОЛЬКО JSON: "
                + "{\"title\": \"короткое название\", \"steps\": [\"шаг\", ...]}. "
                + "Не больше одного предложения на шаг, без markdown."
            user = "Задача пользователя:\n\(request)"
        } else {
            system = "You are the orchestrator of the myCoder app. Decompose the task into atomic, "
                + "independently verifiable steps. Reply with JSON ONLY: "
                + "{\"title\": \"short title\", \"steps\": [\"step\", ...]}. "
                + "One sentence per step, no markdown."
            user = "User task:\n\(request)"
        }
        let messages = [
            DirectChatMessage(role: "system", content: system),
            DirectChatMessage(role: "user", content: user),
        ]
        let answer: String?
        do {
            if let complete {
                answer = try await complete(messages)
            } else {
                answer = try await InternalModelRunner.complete(messages: messages)
            }
        } catch {
            answer = nil
        }
        let steps = answer.map { OrchestratorGoalLogic.parseSteps(from: $0) } ?? []
        return OrchestratorGoalLogic.plan(from: steps, fallbackRequest: request)
    }
}

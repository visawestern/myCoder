import Foundation

import MyCoderCore
import MyCoderStorage
/// Маршрутизирует вызов `ask_user` в циклах ОБЫЧНЫХ API-провайдеров
/// (DirectOpenAI, MiMo Serve). Показывает карточку выбора, ждёт ответа
/// пользователя и возвращает `tool_result`. Веб-провайдеры (BrowserAutomation)
/// НЕ затрагиваются (директива 2026-11-14).
package enum InteractiveQuestionRouter {

    /// Если вызов является вопросом — показать карточку, дождаться ответа и
    /// вернуть результат; иначе — nil (обработку продолжает основной цикл).
    ///
    /// Вход: вызов модели, id текущего чата, колбэк показа/скрытия карточки.
    /// Выход: строка `tool_result` или nil.
    /// Зависимости: `PlanQuestionLogic`, `WebQuestionCenter`.
    /// - Input: `call` — WebToolCall, `sessionID` — String, `center` — WebQuestionCenter, `present` — @escaping (PendingQuestionRequest?) -> Void
    /// - Output: String?
    /// - What: Если вызов является вопросом — показать карточку, дождаться ответа и вернуть результат; иначе — nil (обработку продолжает основной цикл).
    /// - Dependencies: `WebToolCall`, `WebQuestionCenter`, `PendingQuestionRequest`, `PlanQuestionLogic.isQuestionTool`, `PlanQuestionLogic.questions`, `Re`
    package static func routeIfQuestion(
        call: WebToolCall,
        sessionID: String = "",
        center: WebQuestionCenter = .shared,
        present: @escaping (PendingQuestionRequest?) -> Void
    ) async -> String? {
        guard PlanQuestionLogic.isQuestionTool(call.name) else { return nil }

        let questions = PlanQuestionLogic.questions(fromArguments: call.arguments)
        guard !questions.isEmpty else {
            return "error: ask_user requires 'question'+'options' or a non-empty 'questions' array. Re-emit a valid call."
        }

        let pending = PendingQuestionRequest(
            requestID: "q-\(UUID().uuidString)",
            sessionID: sessionID,
            questions: questions
        )
        center.register(pending)
        await MainActor.run { present(pending) }
        let answers = await center.awaitAnswer(
            requestID: pending.requestID,
            timeoutSeconds: 3600
        ) ?? []
        await MainActor.run { present(nil) }
        return formatResult(answers)
    }

    /// Сериализует ответы пользователя в JSON `tool_result`.
    ///
    /// Вход: массив ответов (по одному на вопрос).
    /// Выход: JSON-строка `{"answers": [...]}`.
    /// Зависимости: нет.
    /// - Input: `answers` — [[String]]
    /// - Output: String
    /// - What: Сериализует ответы пользователя в JSON `tool_result`.
    /// - Dependencies: `JSONSerialization.data`
    package static func formatResult(_ answers: [[String]]) -> String {
        let payload: [String: Any] = ["answers": answers]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{\"answers\":[]}"
    }
}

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
        center: WebQuestionCenter,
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

    /// - Input: already contractor-admitted question, exact attempt owner check and request-specific presenter.
    /// - Output: actual answered question, typed denial/cancellation, or nil for a non-question.
    /// - What: check the old owner and reserve its question together on MainActor;
    ///   never replace a successor or turn an absent/stale answer into fabricated empty JSON.
    /// - Dependencies: WebQuestionCenter's captured mailbox lease.
    @MainActor
    package static func routeCapturedQuestion(call: WebToolCall, sessionID: String,
                center: WebQuestionCenter, isCurrent: () -> Bool,
                present: (PendingQuestionRequest) -> Bool,
                dismiss: (String) -> Void) async -> TurnToolExecution? {
        guard PlanQuestionLogic.isQuestionTool(call.name) else { return nil }
        guard !Task.isCancelled, isCurrent() else {
            return .init(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        let questions = PlanQuestionLogic.questions(fromArguments: call.arguments)
        guard !questions.isEmpty else {
            return .init(text: "error: ask_user requires 'question'+'options' or a non-empty 'questions' array. Re-emit a valid call.",
                         disposition: .denied)
        }
        let request = PendingQuestionRequest(requestID: "q-\(UUID().uuidString)", sessionID: sessionID,
                                             questions: questions, replyOrigin: .capturedLocal)
        // No suspension between owner recheck and actual mailbox registration.
        guard !Task.isCancelled, isCurrent() else {
            return .init(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        guard center.registerCapturedIfFree(request) else {
            return .init(text: "Not presented: another interactive question is still awaiting its owner.",
                         disposition: .denied)
        }
        let presented = present(request)
        guard !Task.isCancelled, isCurrent() else {
            if center.finishCaptured(requestID: request.requestID) { dismiss(request.requestID) }
            return .init(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        guard presented else {
            if center.finishCaptured(requestID: request.requestID) { dismiss(request.requestID) }
            return .init(text: "Not presented: no exact captured question card was available.",
                         disposition: .denied)
        }
        let answers = await center.awaitAnswer(requestID: request.requestID)
        let owned = center.finishCaptured(requestID: request.requestID)
        if owned { dismiss(request.requestID) }
        guard owned, !Task.isCancelled, isCurrent(), let answers else {
            return .init(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        return .init(text: formatResult(answers))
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

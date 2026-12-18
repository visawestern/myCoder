import MyCoderCore
import MyCoderStorage
package enum ServeResponseFeedbackLogic {
    /// - Input: число ответов, текст, reasoning, tool-активность.
    /// - Output: текст ошибки пустого завершения или nil.
    /// - What: при нуле ответов отдаёт стандартное сообщение, иначе проверяет содержимое.
    /// - Dependencies: `ProviderResponseValidationLogic`.
    package static func failureMessage(responseCount: Int,
                               text: String?,
                               reasoning: String?,
                               hasToolActivity: Bool) -> String? {
        guard responseCount > 0 else {
            return ProviderResponseValidationLogic.emptyCompletionMessage
        }
        return failureMessage(
            text: text ?? "",
            reasoning: reasoning ?? "",
            hasToolActivity: hasToolActivity
        )
    }

    /// - Input: текст, reasoning, tool-активность.
    /// - Output: текст ошибки или nil, если ответ содержательный.
    /// - What: делегирует проверку пустого завершения.
    /// - Dependencies: `ProviderResponseValidationLogic.shouldReportEmptyCompletion`.
    package static func failureMessage(text: String,
                               reasoning: String,
                               hasToolActivity: Bool) -> String? {
        guard ProviderResponseValidationLogic.shouldReportEmptyCompletion(
            text: text,
            reasoning: reasoning,
            hasToolActivity: hasToolActivity
        ) else { return nil }
        return ProviderResponseValidationLogic.emptyCompletionMessage
    }
}

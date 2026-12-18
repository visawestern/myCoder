import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProviderResponseValidationLogic {
    package static let emptyCompletionMessage =
        "The provider returned an empty response. Check the selected model and retry."

    /// - Input: `content` или nil.
    /// - Output: true, если после trim остался текст.
    /// - What: отличает пустой ответ от содержательного.
    /// - Dependencies: нет.
    package static func hasVisibleContent(_ content: String?) -> Bool {
        guard let content else { return false }
        return !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// - Input: текст, reasoning, была ли активность инструментов.
    /// - Output: true, если ход пустой и надо сообщить об этом.
    /// - What: требует отсутствия видимого текста, reasoning и tool-активности.
    /// - Dependencies: `hasVisibleContent`.
    package static func shouldReportEmptyCompletion(
        text: String?,
        reasoning: String?,
        hasToolActivity: Bool
    ) -> Bool {
        !hasVisibleContent(text) && !hasVisibleContent(reasoning) && !hasToolActivity
    }
}

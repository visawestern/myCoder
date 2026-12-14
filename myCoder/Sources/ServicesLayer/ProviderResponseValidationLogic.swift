import Foundation
import MyCoderCore
import MyCoderStorage

package enum ProviderResponseValidationLogic {
    package static let emptyCompletionMessage =
        "The provider returned an empty response. Check the selected model and retry."

    package static func hasVisibleContent(_ content: String?) -> Bool {
        guard let content else { return false }
        return !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    package static func shouldReportEmptyCompletion(
        text: String?,
        reasoning: String?,
        hasToolActivity: Bool
    ) -> Bool {
        !hasVisibleContent(text) && !hasVisibleContent(reasoning) && !hasToolActivity
    }
}

import Foundation

import MyCoderCore
import MyCoderStorage
package enum UndoActionResult: Equatable {
    case undone
    case nothingToUndo
    case failed(String)
}

package enum UndoActionFeedbackTone: Equatable {
    case success
    case warning
    case error
}

package enum UndoActionFeedbackLogic {
    /// - Input: `result` — итог undo.
    /// - Output: тон уведомления.
    /// - What: undone → success, nothingToUndo → warning, failed → error.
    /// - Dependencies: `UndoActionResult`, `UndoActionFeedbackTone`.
    package static func tone(for result: UndoActionResult) -> UndoActionFeedbackTone {
        switch result {
        case .undone: return .success
        case .nothingToUndo: return .warning
        case .failed: return .error
        }
    }

    /// - Input: `result` — итог undo.
    /// - Output: текст для пользователя.
    /// - What: маппит результат на короткое сообщение.
    /// - Dependencies: `UndoActionResult`.
    package static func message(for result: UndoActionResult) -> String {
        switch result {
        case .undone:
            return "Last file change undone."
        case .nothingToUndo:
            return "Nothing to undo."
        case .failed(let reason):
            return "Undo failed: \(reason)"
        }
    }
}

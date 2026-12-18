import Foundation

import MyCoderCore
import MyCoderStorage
/// Chooses where the chat-loading spinner appears. During a session switch the
/// store is cleared first, so the spinner belongs in the empty chat body; a
/// same-session refresh keeps the rows and gets a slim inline indicator.
package enum ChatLoadingIndicatorLogic {
    package enum Presentation: Equatable {
        case hidden
        case centered
        case inline
    }

    /// - Input: `isLoading` — идёт ли ответ; `messageCount` — число сообщений в чате.
    /// - Output: `.hidden`, `.centered` (пустой чат) или `.inline`.
    /// - What: выбирает место индикатора загрузки.
    /// - Dependencies: `Presentation`.
    package static func presentation(isLoading: Bool,
                             messageCount: Int) -> Presentation {
        guard isLoading else { return .hidden }
        return messageCount == 0 ? .centered : .inline
    }
}

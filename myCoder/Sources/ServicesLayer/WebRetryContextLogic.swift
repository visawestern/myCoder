import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebRetryContextLogic {
    /// - Input: `originalIsFirst` — было ли сообщение первым в исходной истории.
    /// - Output: true, если retry идёт с первого сообщения.
    /// - What: сохраняет признак «первое сообщение» при повторе запроса.
    /// - Dependencies: нет.
    package static func isFirstMessageForRetry(originalIsFirst: Bool) -> Bool {
        originalIsFirst
    }
}

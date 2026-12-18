import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebChatCancellationLogic {
    /// - Input: `isCancelled` — пришла ли отмена во время работы web-драйвера.
    /// - Output: true, если после драйвера цикл должен остановиться.
    /// - What: пробрасывает флаг отмены как решение об остановке.
    /// - Dependencies: нет.
    package static func shouldStopAfterDriver(isCancelled: Bool) -> Bool {
        isCancelled
    }
}

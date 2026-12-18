import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Одноместный флаг завершения хода: состояние под `Mutex`, без `@unchecked`.
package final class WebChatCompletionSignal: Sendable {

    package init() {}

    private let didComplete = Mutex(false)

    /// - Input: событие web-чата.
    /// - Output: нет.
    /// - What: ставит флаг, если событие означает завершение.
    /// - Dependencies: `WebSendCompletionLogic`, `Mutex`.
    package func recordIfCompleted(_ event: WebChatEvent) {
        guard WebSendCompletionLogic.recordsCompletion(for: event) else { return }
        didComplete.withLock { $0 = true }
    }

    /// - Input: нет.
    /// - Output: был ли флаг (сбрасывается).
    /// - What: одноразовое чтение.
    /// - Dependencies: `Mutex`.
    package func take() -> Bool {
        didComplete.withLock { value in
            let current = value
            value = false
            return current
        }
    }
}

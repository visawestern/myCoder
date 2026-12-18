import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Bridges synchronous WebChatDriver events to the MainActor turn coordinator.
/// Exactly one reason is retained; later duplicate injection errors are ignored.
/// Одноместная причина повтора: состояние под `Mutex`, без `@unchecked`.
package final class WebChatRetrySignal: Sendable {

    package init() {}

    private let reason = Mutex<String?>(nil)

    /// - Input: причина повтора.
    /// - Output: нет.
    /// - What: сохраняет ПЕРВУЮ причину, повторы игнорирует.
    /// - Dependencies: `Mutex`.
    package func record(_ value: String) {
        reason.withLock { current in
            if current == nil { current = value }
        }
    }

    /// - Input: нет.
    /// - Output: сохранённая причина (сбрасывается) или nil.
    /// - What: одноразовое чтение.
    /// - Dependencies: `Mutex`.
    package func take() -> String? {
        reason.withLock { current in
            let value = current
            current = nil
            return value
        }
    }
}

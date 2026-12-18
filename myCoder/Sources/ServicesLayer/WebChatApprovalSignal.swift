import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Одноместное сообщение одобрения: состояние под `Mutex`, без `@unchecked`.
package final class WebChatApprovalSignal: Sendable {

    package init() {}

    private let message = Mutex<String?>(nil)

    /// - Input: текст одобрения.
    /// - Output: нет.
    /// - What: сохраняет ПЕРВОЕ сообщение, повторы игнорирует.
    /// - Dependencies: `Mutex`.
    package func record(_ value: String) {
        message.withLock { current in
            if current == nil { current = value }
        }
    }

    /// - Input: нет.
    /// - Output: сохранённое сообщение (сбрасывается) или nil.
    /// - What: одноразовое чтение.
    /// - Dependencies: `Mutex`.
    package func take() -> String? {
        message.withLock { current in
            let value = current
            current = nil
            return value
        }
    }
}

import Foundation
import Synchronization

/// Сигнал «Повторить сейчас» (книга улучшений, п. 1.2): кнопка рядом со
/// статусом ожидания прерывает паузу перед следующей попыткой. Потокобезопасен
/// через `Mutex` (книга, п. 4.2) и не держит ссылку на вью.
package final class RetryNowSignal: Sendable {
    private let requested = Mutex(false)

    package init() {}

    /// - Input: нет.
    /// - Output: нет.
    /// - What: ставит запрос немедленного повтора; его заберёт ближайшая пауза.
    /// - Dependencies: `Mutex`.
    package func request() {
        requested.withLock { $0 = true }
    }

    /// - Input: нет.
    /// - Output: true, если запрос был (флаг сбрасывается).
    /// - What: одноразовое чтение запроса.
    /// - Dependencies: `Mutex`.
    package func consume() -> Bool {
        requested.withLock { value in
            let current = value
            value = false
            return current
        }
    }
}

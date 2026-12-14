import Foundation
import MyCoderCore
import MyCoderStorage

/// Одноместный флаг завершения хода: состояние под NSLock, @unchecked только из-за non-Sendable сырого состояния внутри.
package final class WebChatCompletionSignal: @unchecked Sendable {

    package init() {}

    private let lock = NSLock()
    private var didComplete = false

    package func recordIfCompleted(_ event: WebChatEvent) {
        guard WebSendCompletionLogic.recordsCompletion(for: event) else { return }
        lock.lock()
        didComplete = true
        lock.unlock()
    }

    package func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let value = didComplete
        didComplete = false
        return value
    }
}

import Foundation
import MyCoderCore
import MyCoderStorage

/// Одноместное сообщение одобрения: состояние под NSLock (Phase 4.3).
package final class WebChatApprovalSignal: @unchecked Sendable {

    package init() {}

    private let lock = NSLock()
    private var message: String?

    package func record(_ value: String) {
        lock.lock()
        defer { lock.unlock() }
        if message == nil { message = value }
    }

    package func take() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let value = message
        message = nil
        return value
    }
}

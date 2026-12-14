import Foundation
import MyCoderCore
import MyCoderStorage

/// Bridges synchronous WebChatDriver events to the MainActor turn coordinator.
/// Exactly one reason is retained; later duplicate injection errors are ignored.
/// Одноместная причина повтора: состояние под NSLock (Phase 4.3).
package final class WebChatRetrySignal: @unchecked Sendable {

    package init() {}

    private let lock = NSLock()
    private var reason: String?

    package func record(_ value: String) {
        lock.lock()
        defer { lock.unlock() }
        if reason == nil { reason = value }
    }

    package func take() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let value = reason
        reason = nil
        return value
    }
}

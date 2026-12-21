import Foundation
import Synchronization

/// Owns one AppState's NotificationCenter registrations. ARC can release the
/// state off the main actor, so its non-Sendable tokens stay under the mutex.
package final class AppStateNotificationObservers: Sendable {
    private let tokens = Mutex<[any NSObjectProtocol]>([])

    package init() {}

    /// - Input: notification name, delivery queue, and observer callback.
    /// - Output: none.
    /// - What: keeps a registration alive until this owner removes it.
    /// - Dependencies: NotificationCenter, tokens.
    package func add(
        forName name: Notification.Name, queue: OperationQueue?,
        using callback: @escaping @Sendable (Notification) -> Void
    ) {
        tokens.withLock { observations in
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: queue, using: callback)
            observations.append(token)
        }
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: takes the current registrations once; removal runs outside the lock.
    /// - Dependencies: NotificationCenter, tokens.
    package func removeAll() {
        let removed = tokens.withLock { observations in
            let removed = observations
            observations = []
            return removed
        }
        for token in removed {
            NotificationCenter.default.removeObserver(token)
        }
    }

    deinit { removeAll() }
}

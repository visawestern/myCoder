import Foundation

import MyCoderCore
import MyCoderStorage
/// Bounded concurrency for parallel sub-agents: at most `limit` run at once,
/// the rest wait in FIFO order. An actor because acquires arrive from several
/// tasks at the same time.
package actor AsyncSemaphore {
    private let limit: Int
    private var used = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    package init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// - Input: none
    /// - Output: none (returns holding a slot)
    /// - What: takes a slot or suspends in FIFO order
    /// - Dependencies: waiters
    package func acquire() async {
        if used < limit {
            used += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    /// - Input: none
    /// - Output: none
    /// - What: hands the slot to the next waiter or frees it
    /// - Dependencies: waiters
    package func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            // The slot is handed over directly: `used` stays the same.
            next.resume()
        } else {
            used = max(0, used - 1)
        }
    }
}

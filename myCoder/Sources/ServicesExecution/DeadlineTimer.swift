import Dispatch
import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage

/// Relative deadlines on one dedicated thread. The thread itself runs callbacks
/// so starvation of GCD or Swift's cooperative pool cannot defer the timeout.
/// Both deadline comparisons and sleeping use the same monotonic uptime clock.
package final class DeadlineTimer: Sendable {

    /// Общий экземпляр процесса (книга, п. 3.4): один поток таймера на приложение, не на окно.
    package static let shared = DeadlineTimer()

    private struct Entry: Sendable {
        let due: TimeInterval
        let fire: @Sendable () -> Void
    }

    private struct State: Sendable {
        var entries: [Entry] = []
        var threadStarted = false
        /// There is at most one unacknowledged semaphore signal.
        var wakePending = false
    }

    private enum Next {
        case wait(until: DispatchTime)
        case fire([Entry])
    }

    private let state = Mutex(State())
    private let wake = DispatchSemaphore(value: 0)

    private init() {}

    /// - Input: a relative delay and a callback safe to run on the timer thread.
    /// - Output: none; a negative delay is an already elapsed deadline.
    /// - What: enqueues once and wakes the single thread to reevaluate its earliest deadline.
    /// - Dependencies: uptimeSeconds, state, wake, Thread.
    package func schedule(after seconds: TimeInterval, fire: @escaping @Sendable () -> Void) {
        let now = Self.uptimeSeconds()
        // An invalid interval must not poison the ordered queue. Expire it
        // immediately rather than making a caller wait indefinitely.
        let due = seconds.isNaN ? now : now + seconds
        let shouldStart = state.withLock { queue in
            queue.entries.append(Entry(due: due, fire: fire))
            if !queue.wakePending {
                queue.wakePending = true
                wake.signal()
            }
            guard !queue.threadStarted else { return false }
            queue.threadStarted = true
            return true
        }
        guard shouldStart else { return }
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "com.mycoder.deadline-timer"
        thread.stackSize = 512 * 1024
        thread.start()
    }

    /// - Input: none.
    /// - Output: uptime in seconds for comparison and ordering.
    /// - What: uses the same absolute monotonic timeline as the semaphore timed wait.
    /// - Dependencies: DispatchTime.uptimeNanoseconds.
    private static func uptimeSeconds() -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    /// - Input: a future deadline on DispatchTime's uptime clock.
    /// - Output: equivalent deadline, or distantFuture for an unreachable time.
    /// - What: rounds up to avoid waking before the deadline at the nanosecond boundary.
    /// - Dependencies: DispatchTime, UInt64.
    private static func waitDeadline(_ due: TimeInterval) -> DispatchTime {
        let nanos = (due * 1_000_000_000).rounded(.up)
        guard nanos < Double(UInt64.max) else { return .distantFuture }
        return DispatchTime(uptimeNanoseconds: UInt64(nanos))
    }

    /// - Input: none.
    /// - Output: the next sleep or the ordered batch whose deadlines passed.
    /// - What: snapshots and removes due work under one lock; leaves callbacks for the worker.
    /// - Dependencies: state, uptimeSeconds, waitDeadline.
    private func next() -> Next {
        state.withLock { queue in
            guard let earliest = queue.entries.min(by: { $0.due < $1.due })?.due else {
                return .wait(until: .distantFuture)
            }
            let now = Self.uptimeSeconds()
            guard earliest <= now else { return .wait(until: Self.waitDeadline(earliest)) }
            var due: [Entry] = []
            queue.entries.removeAll { entry in
                guard entry.due <= now else { return false }
                due.append(entry)
                return true
            }
            return .fire(due)
        }
    }

    /// - Input: none.
    /// - Output: never returns for the process-owned timer.
    /// - What: waits on the dedicated thread and fires callbacks outside the mutex.
    /// - Dependencies: state, wake, next.
    private func loop() {
        while true {
            switch next() {
            case .wait(let deadline):
                if wake.wait(timeout: deadline) == .success {
                    // A scheduler that arrives before this acknowledgement is
                    // covered by the next queue read, not by a second signal.
                    state.withLock { $0.wakePending = false }
                }
            case .fire(let entries):
                // Stable order for equal deadlines, including an overdue batch
                // produced from within a callback.
                for entry in entries.sorted(by: { $0.due < $1.due }) { entry.fire() }
            }
        }
    }
}

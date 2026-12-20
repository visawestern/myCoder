import Foundation

import MyCoderCore
import MyCoderStorage
/// Deadlines on a dedicated thread.
///
/// Neither GCD's global queue nor Swift's cooperative pool can be trusted to
/// run a timer on time. Under load — the full selftest runs thousands of
/// parallel tests, many of them blocking a thread — a timer scheduled there
/// fired SECONDS late (measured: 4.2 s for a 100 ms deadline), and a late
/// deadline is exactly what this timer exists to prevent: the caller waits
/// longer than the budget it was promised.
///
/// One dedicated thread owns every deadline: it waits for the earliest due
/// date and fires the callbacks itself. The timing then depends on nothing
/// but the clock, never on how busy the process is.
///
/// Книга, п. 4.2 — одно из трёх оставшихся исключений `@unchecked Sendable`.
/// Поток таймера спит до ближайшего срока и просыпается от нового, более
/// раннего: нужно ожидание с таймаутом и сигналом (`NSCondition`), которого
/// у `Mutex` нет. Всё изменяемое (`entries`, `threadStarted`) читается и
/// пишется только под `condition`; колбэки вызываются вне него.
/// Тест: `ServicesExecutionTests/DeadlineTimerConcurrencyTests`.
package final class DeadlineTimer: @unchecked Sendable {

    /// Общий экземпляр процесса (книга, п. 3.4): один поток таймера на
    /// приложение; экземпляр на окружение плодил бы потоки без пользы.
    package static let shared = DeadlineTimer()

    private struct Entry {
        /// Absolute fire time (seconds since 1970).
        package let due: TimeInterval
        package let fire: () -> Void
    }

    private let condition = NSCondition()
    private var entries: [Entry] = []
    private var threadStarted = false

    /// Fires `fire` after `seconds`. The callback runs on the timer thread.
    /// - Input: `seconds` — TimeInterval, `fire` — @escaping () -> Void
    /// - Output: нет
    /// - What: Fires `fire` after `seconds`. The callback runs on the timer thread.
    /// - Dependencies: `TimeInterval`, `Entry`, `Thread`
    package func schedule(after seconds: TimeInterval, fire: @escaping () -> Void) {
        let due = Date().addingTimeInterval(seconds)
        condition.lock()
        entries.append(Entry(due: due.timeIntervalSince1970, fire: fire))
        if !threadStarted {
            threadStarted = true
            let thread = Thread { [weak self] in self?.loop() }
            thread.name = "com.mycoder.deadline-timer"
            thread.stackSize = 512 * 1024
            thread.start()
        }
        condition.signal()
        condition.unlock()
    }

    /// Wait for the earliest deadline, fire everything that is due, repeat.
    /// - Input: нет
    /// - Output: нет
    /// - What: Wait for the earliest deadline, fire everything that is due, repeat.
    /// - Dependencies: `Entry`
    private func loop() {
        while true {
            condition.lock()
            if entries.isEmpty {
                condition.wait()
                condition.unlock()
                continue
            }
            let now = Date().timeIntervalSince1970
            let earliest = entries.map(\.due).min() ?? now
            let remaining = earliest - now
            if remaining > 0 {
                // Timed wait: wakes up when a new deadline arrives sooner.
                _ = condition.wait(until: Date().addingTimeInterval(remaining))
                condition.unlock()
                continue
            }
            var due: [Entry] = []
            entries.removeAll { entry in
                if entry.due <= now {
                    due.append(entry)
                    return true
                }
                return false
            }
            condition.unlock()
            // Несколько сроков могли истечь, пока поток вызывал предыдущий callback.
            // Стабильная сортировка сохраняет порядок постановки при равных сроках.
            due.sort { $0.due < $1.due }
            for entry in due {
                entry.fire()
            }
        }
    }
}

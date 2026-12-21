import Foundation
import Synchronization
import Testing
@testable import MyCoderServicesExecution

/// Книга, п. 4.2: монотонные сроки обрабатывает отдельный поток.
/// Проверяем, что параллельные записи не теряются, исполняются по сроку,
/// а новый более ранний срок будит уже ожидающий поток.
@Suite("DeadlineTimer — monotonic dedicated deadlines (book 4.2)", .serialized, .timeLimit(.minutes(1)))
struct DeadlineTimerConcurrencyTests {

    @Test("1000 сроков из разных потоков: каждый срабатывает ровно один раз")
    func concurrentSchedulesFireOnce() async throws {
        let fired = Mutex<[Int: Int]>([:])
        DispatchQueue.concurrentPerform(iterations: 1_000) { index in
            DeadlineTimer.shared.schedule(after: 0.05 + Double(index % 10) * 0.01) {
                fired.withLock { $0[index, default: 0] += 1 }
            }
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while fired.withLock({ $0.count }) < 1_000, ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let counts = fired.withLock { $0 }
        #expect(counts.count == 1_000)
        #expect(counts.values.allSatisfy { $0 == 1 }, "срок сработал больше одного раза")
    }

    @Test("Несколько уже истёкших сроков исполняются по сроку, а не очередности постановки")
    func overdueBatchFiresByDeadline() async throws {
        let order = Mutex<[String]>([])
        let timer = DeadlineTimer.shared
        // На том же потоке за один callback помещаем обе записи в очередь:
        // они уже готовы, но ни одна не сработает до возврата из этого блока.
        timer.schedule(after: 0) {
            timer.schedule(after: 0) { order.withLock { $0.append("late") } }
            timer.schedule(after: -60) { order.withLock { $0.append("early") } }
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while order.withLock({ $0.count }) < 2, ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(order.withLock { $0 } == ["early", "late"])
    }

    @Test("Более ранний срок, поставленный позже, будит поток и срабатывает первым")
    func earlierDeadlineFiresFirst() async throws {
        let order = Mutex<[String]>([])
        DeadlineTimer.shared.schedule(after: 0.6) { order.withLock { $0.append("late") } }
        // Allow the timer to enter its later wait before an earlier deadline arrives.
        try await Task.sleep(for: .milliseconds(30))
        DeadlineTimer.shared.schedule(after: 0.1) { order.withLock { $0.append("early") } }
        try await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(order.withLock { $0 } == ["early", "late"])
    }
}

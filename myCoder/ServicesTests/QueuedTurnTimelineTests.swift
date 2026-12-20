import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

@MainActor
@Suite("Время Direct: ожидание в очереди композитора (2.4)")
struct QueuedTurnTimelineTests {
    private final class Clock: Sendable {
        private let date = Mutex(Date(timeIntervalSinceReferenceDate: 1_000))
        var now: Date { date.withLock { $0 } }
        func spend(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
    }

    @Test("Пауза и обычная отправка включают очередь отдельно от подготовки")
    func drainPreservesQueueTime() throws {
        let clock = Clock()
        let queue = MessageQueue()
        let taskID = UUID()
        var received: QueuedMessage?
        queue.setOnProcess { received = $0 }
        queue.enqueue(text: "задача", type: .build, sessionID: "chat-b",
                      expectedTaskID: taskID, queuedSince: .init(now: clock.now))
        queue.pause()
        clock.spend(6)
        queue.processNext()
        #expect(received == nil)
        queue.resume()
        queue.processNext()
        let queued = try #require(received)
        #expect(queued.sessionID == "chat-b")
        #expect(queued.expectedTaskID == taskID)

        let timing = TurnTimeline(queuedSince: queued.queuedSince, now: { clock.now })
        timing.beginPreparation()
        clock.spend(3)
        #expect(timing.finishPreparation() == "⏱ контекст и подготовка: 3.00 с")
        timing.beginDelivery()
        clock.spend(1)
        #expect(timing.summary(completed: true) ==
            "⏱ ход завершён за 10.00 с: ожидание в очереди 6.00 · контекст и подготовка 3.00 · "
            + "фон 0.00 · модель 0.00 · ремонт 0.00 · одобрение 0.00 · инструменты 0.00 · "
            + "запись результата 1.00 · вне этапов 0.00")
        #expect(timing.summary(completed: true) == nil)
    }

    @Test("Перенос неизменённого сообщения не теряет прежнее время; Stop измеряет частичную подготовку")
    func requeueThenForceRetainsOriginalTime() throws {
        let clock = Clock()
        let queue = MessageQueue()
        var original: QueuedMessage?
        queue.setOnProcess { original = $0 }
        queue.enqueue(text: "a", type: .build, sessionID: "chat-a", queuedSince: .init(now: clock.now))
        clock.spend(4)
        queue.processNext()
        let deferred = try #require(original)
        queue.enqueue(text: deferred.text, type: deferred.type, sessionID: deferred.sessionID,
                      queuedSince: deferred.queuedSince)
        clock.spend(2)
        queue.enqueue(text: "b", type: .build, sessionID: "chat-b", queuedSince: .init(now: clock.now))
        let id = try #require(queue.pendingMessages.first?.id)
        let forced = try #require(queue.remove(id: id))
        #expect(forced.sessionID == "chat-a")
        #expect(queue.pendingMessages.map(\.sessionID) == ["chat-b"])
        clock.spend(3) // Отмена прошлого хода перед новой отправкой.
        let timing = TurnTimeline(queuedSince: forced.queuedSince, now: { clock.now })
        timing.beginPreparation()
        clock.spend(1)
        #expect(timing.summary(completed: false) ==
            "⏱ ход прерван за 10.00 с: ожидание в очереди 9.00 · контекст и подготовка 1.00 · "
            + "фон 0.00 · модель 0.00 · ремонт 0.00 · одобрение 0.00 · инструменты 0.00 · "
            + "вне этапов 0.00 · оборван на этапе «контекст и подготовка»")

        let remaining = try #require(queue.pendingMessages.first)
        let other = TurnTimeline(queuedSince: remaining.queuedSince, now: { clock.now })
        #expect(other.summary(completed: false)?.contains("ожидание в очереди 4.00") == true)
    }

    @Test("Немедленная отправка сохраняет прежний формат без очереди")
    func immediateHasNoQueue() {
        let clock = Clock()
        let timing = TurnTimeline(now: { clock.now })
        timing.beginPreparation()
        clock.spend(2)
        #expect(timing.summary(completed: false) ==
            "⏱ ход прерван за 2.00 с: контекст и подготовка 2.00 · фон 0.00 · модель 0.00 · "
            + "ремонт 0.00 · одобрение 0.00 · инструменты 0.00 · вне этапов 0.00 · "
            + "оборван на этапе «контекст и подготовка»")
    }
}

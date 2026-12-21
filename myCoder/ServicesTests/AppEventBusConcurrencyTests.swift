import Combine
import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

/// Книга, п. 4.2: шина событий переведена с `@unchecked Sendable` + `NSLock`
/// на `Mutex`. Тесты бьют каждую секцию из многих задач сразу.
@Suite("AppEventBus — Mutex concurrency (book 4.2)", .timeLimit(.minutes(1)))
struct AppEventBusConcurrencyTests {

    @Test("1000 одновременных publish: seq уникальны и идут подряд")
    func concurrentPublishKeepsSequence() async {
        let bus = AppEventBus()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<1_000 {
                group.addTask { bus.publish("bulk", payload: ["i": index]) }
            }
        }
        let events = bus.buffered(after: 0)
        #expect(bus.lastSeq == 1_000)
        #expect(events.map(\.seq) == Array(1...1_000))
    }

    @Test("Событие между проверкой буфера и постановкой в ожидание не теряется")
    func waiterNeverMissesRacingPublish() async {
        let bus = AppEventBus()
        bus.publish("old", payload: [:])
        let since = bus.lastSeq
        let timeoutStarts = Mutex(0)
        let events = await bus.events(after: since, waitTimeout: 5, afterInitialMiss: {
            bus.publish("race", payload: ["value": "in the gap"])
        }, scheduleTimeout: { finish in
            timeoutStarts.withLock { $0 += 1 }
            // Make an incorrect timeout path return immediately, so the
            // regression fails on the branch, not on an elapsed-time bound.
            finish()
        })
        #expect(events.map(\.seq) == [since + 1])
        #expect(events.map(\.type) == ["race"])
        #expect(events.first?.payload["value"] as? String == "in the gap")
        #expect(timeoutStarts.withLock { $0 } == 0, "буфер должен разбудить запрос без таймаута")
    }

    @Test("Публикация после регистрации и устаревший таймаут завершают запрос один раз")
    func publishAndTimeoutUseOneContinuation() async {
        let bus = AppEventBus()
        let timeoutStarts = Mutex(0)
        let events = await bus.events(after: 0, waitTimeout: 5, afterInitialMiss: {}, scheduleTimeout: { finish in
            timeoutStarts.withLock { $0 += 1 }
            bus.publish("registered", payload: [:])
            finish()
        })
        #expect(timeoutStarts.withLock { $0 } == 1)
        #expect(events.map(\.seq) == [1])
        #expect(events.map(\.type) == ["registered"])
    }

    @Test("loadingChanged из 1000 задач публикует переход ровно один раз")
    func loadingTransitionPublishedOnce() async {
        let bus = AppEventBus()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<1_000 { group.addTask { bus.loadingChanged(true) } }
        }
        #expect(bus.buffered(after: 0).map(\.type) == ["generation.started"])
    }

    @Test("Повторное принятие подписок отклоняется")
    func subscriptionsAdoptedOnce() {
        let bus = AppEventBus()
        let observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("book42.test"), object: nil, queue: nil) { _ in }
        defer { NotificationCenter.default.removeObserver(observer) }
        #expect(!bus.isInstalled)
        #expect(bus.adoptSubscriptions([.init {}], goalObserver: observer))
        #expect(bus.isInstalled)
        #expect(!bus.adoptSubscriptions([.init {}], goalObserver: observer))
    }
}

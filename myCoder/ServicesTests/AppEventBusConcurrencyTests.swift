import Combine
import Foundation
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
        for round in 0..<200 {
            let since = bus.lastSeq
            let clock = ContinuousClock()
            let started = clock.now
            async let received = bus.events(after: since, waitTimeout: 5)
            bus.publish("race", payload: ["round": round])
            let events = await received
            #expect(events.map(\.seq) == [since + 1])
            #expect(clock.now - started < .seconds(2), "ожидающий проспал событие до таймаута")
        }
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

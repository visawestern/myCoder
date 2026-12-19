import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Интервалы повторов на виртуальных часах")
struct RetryCountdownTests {
    @Test("Повтор доступен только во время паузы нужной панели, отмена сразу скрывает кнопку")
    func waitState() async throws {
        let active = RetryNowSignal()
        let other = RetryNowSignal()
        #expect(!active.isWaiting)
        do {
            _ = try await RequestRetryPolicy.sleep(30, retryNow: active, sleep: { _ in
                #expect(active.isWaiting)
                #expect(!other.isWaiting)
                throw CancellationError()
            })
            Issue.record("Ожидалась отмена")
        } catch is CancellationError {}
        #expect(!active.isWaiting)
    }

    @Test("Опоздания планировщика не растягивают 5 минут ожидания")
    func lateWakeups() async throws {
        let clock = Mutex<TimeInterval>(0)
        let interrupted = try await RequestRetryPolicy.sleep(300, retryNow: RetryNowSignal(), sleep: { step in
            clock.withLock { $0 += step * 2 }
        }, elapsedClock: { clock.withLock { $0 } }, onCountdown: { _ in })
        #expect(!interrupted)
        #expect(clock.withLock { $0 } == 300)
    }

    @Test("429 и 503: час сброса не влияет на интервалы, статус обновляется не реже 5 с",
          arguments: [429, 503])
    func countdown(status: Int) async throws {
        let clock = Mutex<TimeInterval>(0)
        var attempts: [TimeInterval] = []
        var statusTimes: [TimeInterval] = []
        var delays: [TimeInterval] = []
        var reset: Date?
        var resetChanged = false
        try await RequestRetryPolicy.withRetries(
            sleep: { step in clock.withLock { $0 += step } },
            jitter: { 0 },
            onRetry: { notice in
                delays.append(notice.delaySeconds)
                reset = notice.claimedReset
            },
            onStatus: { notice in
                let now = clock.withLock { $0 }
                statusTimes.append(now)
                if notice.claimedReset != reset { resetChanged = true }
                #expect(now - (attempts.last ?? 0) + notice.delaySeconds == delays.last)
            }) {
                attempts.append(clock.withLock { $0 })
                if attempts.count <= 50 {
                    throw DirectChatError.http(status: status, body: "[retry-after: 86400]")
                }
            }
        statusTimes.append(clock.withLock { $0 })
        #expect(attempts.count == 51)
        #expect(delays == [5, 10, 20, 40, 80, 160] + Array(repeating: 300.0, count: 44))
        #expect(zip(statusTimes, statusTimes.dropFirst()).allSatisfy { $1 - $0 == 5 })
        #expect(!resetChanged)
        if status == 429 { #expect(reset != nil) }
    }

    @Test("Книга, п. 1.2: 429 с Retry-After на сутки, затем 503 и успех — паузы 5 и 10 с, сброс только в справке")
    func dayLongRetryAfterThenServerErrorThenSuccess() async throws {
        let clock = Mutex<TimeInterval>(0)
        let statuses = Mutex<[(at: TimeInterval, remaining: TimeInterval, reset: Date?, text: String)]>([])
        let responses: [DirectChatError?] = [.http(status: 429, body: "[retry-after: 86400]"),
                                             .http(status: 503, body: "busy"), nil]
        var calls = 0
        let value = try await RequestRetryPolicy.withRetries(
            sleep: { step in clock.withLock { $0 += step } },
            jitter: { 0 },
            onStatus: { notice in
                let entry = (at: clock.withLock { $0 }, remaining: notice.delaySeconds,
                             reset: notice.claimedReset, text: notice.text)
                statuses.withLock { $0.append(entry) }
            }) { () async throws -> String in
                defer { calls += 1 }
                if let failure = responses[calls] { throw failure }
                return "ok"
            }
        let seen = statuses.withLock { $0 }
        #expect(value == "ok")
        #expect(calls == 3)
        #expect(clock.withLock { $0 } == 15)
        // 429: строка в 0 с и пауза 5 с; 503: строка в 5 с, отсчёт в 10 с, повтор в 15 с.
        #expect(seen.map { $0.at } == [0, 5, 10])
        #expect(seen.map { $0.remaining } == [5, 10, 5])
        // Заявленный сброс через сутки виден в строке 429 справкой, но пауза — 5 с.
        #expect(seen.first?.reset != nil)
        #expect(seen.first?.text.contains(" · ") == true)
        #expect(seen.dropFirst().allSatisfy { $0.reset == nil && !$0.text.contains(" · ") })
    }

    @Test("Отмена во время обратного отсчёта исключает следующий запрос")
    func cancelDuringCountdown() async {
        let count = Mutex(0)
        let task = Task {
            try await RequestRetryPolicy.withRetries(
                sleep: { _ in }, jitter: { 0 },
                onStatus: { notice in
                    if notice.isCountdown { withUnsafeCurrentTask { $0?.cancel() } }
                }) { () async throws -> Void in
                    count.withLock { $0 += 1 }
                    throw DirectChatError.emptyResponse
                }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(count.withLock { $0 } == 2)
    }
}

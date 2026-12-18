import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Интервалы повторов на виртуальных часах")
struct RetryCountdownTests {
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

import Foundation
import Testing
@testable import myCoder

/// Директива 2026-12-16 (п. 1.2 книги улучшений): повторы к модели бесконечны,
/// пауза растёт до потолка 5 минут с джиттером ±10%, прекращает повторы только
/// отмена («Стоп» или выход из программы).
///
/// Входы: поддельные операции и подменённая пауза. Выходы: число попыток и паузы.
@Suite("Request retries — endless, capped at 5 minutes, only Stop ends them")
struct RequestRetryPolicyTests {

    /// Копит паузы вместо сна.
    private final class Sleeps: @unchecked Sendable {
        var values: [TimeInterval] = []
    }

    @Test("Pause grows 5 → 10 → … → 300 s and stays at 300 s")
    func delays() {
        let values = (1...10).map { RequestRetryPolicy.delayBeforeRetry(attempt: $0) }
        #expect(values == [5, 10, 20, 40, 80, 160, 300, 300, 300, 300])
        #expect(RequestRetryPolicy.delayBeforeRetry(attempt: 10_000) == 300)
    }

    @Test("Jitter stays within ±10% and never goes past 300 s")
    func jitter() {
        #expect(abs(RequestRetryPolicy.jittered(100, unit: 1) - 110) < 0.001)
        #expect(abs(RequestRetryPolicy.jittered(100, unit: -1) - 90) < 0.001)
        #expect(abs(RequestRetryPolicy.jittered(300, unit: 1) - 300) < 0.001)
        #expect(abs(RequestRetryPolicy.jittered(300, unit: -1) - 270) < 0.001)
    }

    @Test("50 failures in a row: retries go on and no pause is longer than 300 s")
    func endless() async throws {
        let sleeps = Sleeps()
        var calls = 0
        let value = try await RequestRetryPolicy.withRetries(sleep: { sleeps.values.append($0) }, jitter: { 1 }) { () async throws -> Int in
            calls += 1
            if calls <= 50 { throw DirectChatError.http(status: 503, body: "") }
            return calls
        }
        #expect(value == 51)
        #expect(sleeps.values.count == 50)
        #expect(sleeps.values.allSatisfy { $0 <= 300 })
    }

    @Test("Errors that used to end the turn (401, transport) are retried too")
    func everythingRetries() {
        #expect(RequestRetryPolicy.shouldRetry(DirectChatError.http(status: 401, body: ""), attempt: 100))
        #expect(RequestRetryPolicy.shouldRetry(DirectChatError.transport("reset"), attempt: 100))
        #expect(!RequestRetryPolicy.shouldRetry(CancellationError(), attempt: 0))
    }

    @Test("Stop during a pause: no request after it")
    func stopDuringPause() async {
        var calls = 0
        await #expect(throws: CancellationError.self) {
            _ = try await RequestRetryPolicy.withRetries(sleep: { _ in throw CancellationError() }, jitter: { 0 }) { () async throws -> Int in
                calls += 1
                throw DirectChatError.http(status: 429, body: "")
            }
        }
        #expect(calls == 1)
    }

    @Test("The status shows the provider's claimed reset as a note, not as the wait")
    func noticeText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let notice = RetryNotice(nextAttempt: 3, maxAttempts: nil, delaySeconds: 20,
                                 error: DirectChatError.http(status: 429, body: "[retry-after: 40000]"), now: now)
        #expect(notice.claimedReset == now.addingTimeInterval(40_000))
        #expect(notice.text.contains("20"))
        #expect(notice.text.contains("3"))
    }
}

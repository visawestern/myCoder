import XCTest
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Повторные попытки для транзиентных сбоев ЛЮБЫХ провайдеров:
/// пустые ответы + HTTP 408/429/500/502/503/504; до 10 суммарных
/// попыток; экспоненциальная пауза с потолком 60 секунд. Репорт
/// 2026-10-30: «The provider returned an empty response…» — транзиент,
/// повтор нужен; 429/500/503 тоже подразумевают повтор.
final class RequestRetryPolicyTests: XCTestCase {

    func testEmptyResponsesAreRetryableForAllProviders() {
        XCTAssertTrue(RequestRetryPolicy.isRetryable(DirectChatError.emptyResponse))
        XCTAssertTrue(RequestRetryPolicy.isRetryable(ACPError.emptyResponse))
        XCTAssertTrue(RequestRetryPolicy.isRetryable(MimoServeError.emptyResponse))
    }

    func testRetryableHttpStatusesAreRetryableForAllProviders() {
        for status in [408, 429, 500, 502, 503, 504] {
            XCTAssertTrue(RequestRetryPolicy.isRetryable(DirectChatError.http(status: status, body: "")),
                         "DirectChat 500 should be retryable")
            XCTAssertTrue(RequestRetryPolicy.isRetryable(ACPError.httpError(statusCode: status, message: "")),
                         "ACP \(status) should be retryable")
            XCTAssertTrue(RequestRetryPolicy.isRetryable(MimoServeError.httpError(statusCode: status, message: "")),
                         "MimoServe \(status) should be retryable")
        }
    }

    func testEverythingExceptCancellationIsRetryable() {
        // Директива владельца 2026-12-16: лимиты временные, повторы
        // прекращает только «Стоп». 401/404/неверный запрос тоже повторяются
        // (между повторами вызывающий исправляет ключ/тело).
        XCTAssertTrue(RequestRetryPolicy.isRetryable(DirectChatError.http(status: 401, body: "unauthorized")))
        XCTAssertTrue(RequestRetryPolicy.isRetryable(DirectChatError.http(status: 404, body: "not found")))
        XCTAssertTrue(RequestRetryPolicy.isRetryable(DirectChatError.transport("unreachable")))
        XCTAssertTrue(RequestRetryPolicy.isRetryable(DirectChatError.decode))
        XCTAssertFalse(RequestRetryPolicy.isRetryable(CancellationError()))
    }

    func testShouldRetryIsUnlimitedUnlessTestsSetACap() {
        for attempt in [0, 9, 10, 1000] {
            XCTAssertTrue(RequestRetryPolicy.shouldRetry(DirectChatError.emptyResponse, attempt: attempt),
                         "attempt \(attempt) should be retryable without a cap")
        }
        XCTAssertTrue(RequestRetryPolicy.shouldRetry(DirectChatError.emptyResponse, attempt: 1, maxAttempts: 3))
        XCTAssertFalse(RequestRetryPolicy.shouldRetry(DirectChatError.emptyResponse, attempt: 2, maxAttempts: 3))
        XCTAssertFalse(RequestRetryPolicy.shouldRetry(CancellationError(), attempt: 0))
    }

    func testDelayGrowsExponentiallyAndIsCappedAtFiveMinutes() {
        XCTAssertEqual(RequestRetryPolicy.delayBeforeRetry(attempt: 1), 5.0, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.delayBeforeRetry(attempt: 2), 10.0, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.delayBeforeRetry(attempt: 3), 20.0, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.delayBeforeRetry(attempt: 4), 40.0, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.delayBeforeRetry(attempt: 6), 160.0, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.delayBeforeRetry(attempt: 7), 300.0, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.delayBeforeRetry(attempt: 10), 300.0, accuracy: 0.001)
    }

    func testJitterStaysWithinTenPercentAndCap() {
        XCTAssertEqual(RequestRetryPolicy.jittered(100, unit: 0), 100, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.jittered(100, unit: 1), 110, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.jittered(100, unit: -1), 90, accuracy: 0.001)
        XCTAssertEqual(RequestRetryPolicy.jittered(300, unit: 1), 300, accuracy: 0.001)
    }

    func testRetryNowInterruptsBackoffSleep() async throws {
        let signal = RetryNowSignal()
        signal.request()
        let slept = SleptSeconds()
        try await RequestRetryPolicy.sleep(300, retryNow: signal, sleep: { seconds in
            await slept.add(seconds)
        })
        let noSleep = await slept.value
        XCTAssertEqual(noSleep, 0, "уже запрошенный повтор не спит вовсе")
        XCTAssertFalse(signal.consume(), "сигнал забран один раз")
    }

    func testRetryNowDuringSleepStopsAtNextStep() async throws {
        let signal = RetryNowSignal()
        let slept = SleptSeconds()
        try await RequestRetryPolicy.sleep(30, retryNow: signal, sleep: { seconds in
            await slept.add(seconds)
            let total = await slept.value
            if total >= 1 { signal.request() }
        })
        let total = await slept.value
        XCTAssertEqual(total, 1, accuracy: 0.001, "сон прерван после первого шага 0.5 с")
    }

    func testButtonTicketInterruptsExactlyOneWait() async throws {
        let signal = RetryNowSignal()
        var firstTicket: UUID?
        let firstInterrupted = try await RequestRetryPolicy.sleep(30, retryNow: signal, sleep: { _ in
            guard let ticket = signal.requestableWaitID else { return XCTFail("Missing active wait") }
            firstTicket = ticket
            signal.request(inWait: ticket)
            signal.request(inWait: ticket)
        }, elapsedClock: { 0 })
        XCTAssertTrue(firstInterrupted)
        XCTAssertNil(signal.requestableWaitID)
        let stale = try XCTUnwrap(firstTicket)
        signal.request(inWait: stale)
        var polls = 0
        let secondInterrupted = try await RequestRetryPolicy.sleep(1, retryNow: signal, sleep: { _ in
            polls += 1
            signal.request(inWait: stale)
        }, elapsedClock: { 0 })
        XCTAssertFalse(secondInterrupted)
        XCTAssertEqual(polls, 2)
    }

    func testConsumedAndCancelledButtonRequestsNeverRearm() throws {
        let signal = RetryNowSignal()
        signal.setWaiting(true)
        let first = try XCTUnwrap(signal.requestableWaitID)
        signal.request(inWait: first)
        XCTAssertTrue(signal.consume())
        signal.request(inWait: first)
        XCTAssertFalse(signal.consume())
        signal.setWaiting(false)
        signal.setWaiting(true)
        let second = try XCTUnwrap(signal.requestableWaitID)
        XCTAssertNotEqual(first, second)
        signal.request(inWait: second)
        signal.setWaiting(false)
        XCTAssertFalse(signal.consume())
        XCTAssertFalse(signal.isWaiting)
    }

    func testWithRetriesSucceedsAfterARetry() async throws {
        var calls = 0
        let result = try await RequestRetryPolicy.withRetries(attempts: 3, sleep: { _ in }) {
            calls += 1
            if calls == 1 { throw DirectChatError.emptyResponse }
            return "ok"
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(result, "ok")
    }

    func testWithRetriesGivesUpAfterMaxAttempts() async {
        var calls = 0
        do {
            _ = try await RequestRetryPolicy.withRetries(attempts: 3, sleep: { _ in }) {
                calls += 1
                throw DirectChatError.emptyResponse
            }
            XCTFail("expected the error to surface after retries")
        } catch {
            guard case DirectChatError.emptyResponse = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
        XCTAssertEqual(calls, 3)
    }

    func testHttp429IsRetriedThenSucceeds() async throws {
        var calls = 0
        let result = try await RequestRetryPolicy.withRetries(attempts: 3, sleep: { _ in }) {
            calls += 1
            if calls == 1 { throw DirectChatError.http(status: 429, body: "rate limited") }
            return "ok"
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(result, "ok")
    }

    func testErrorIsRetriedUntilAttemptsCap() async {
        var calls = 0
        do {
            _ = try await RequestRetryPolicy.withRetries(attempts: 5, sleep: { _ in }) {
                calls += 1
                throw DirectChatError.http(status: 404, body: "not found")
            }
            XCTFail("expected the error to surface")
        } catch {
            guard case DirectChatError.http(let status, _) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(status, 404)
        }
        XCTAssertEqual(calls, 5)
    }

    func testCancellationDuringBackoffStopsRetries() async {
        // F-LLM-12: пауза между попытками глотала отмену (try?) — после Stop
        // долбил провайдера ещё несколько раз. Отмена обязана прерывать цикл.
        let counter = CallCounter()
        let task = Task {
            try await RequestRetryPolicy.withRetries(attempts: 3) { () async throws -> Int in
                await counter.bump()
                throw DirectChatError.http(status: 500, body: "boom")
            }
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
        let calls = await counter.value
        XCTAssertEqual(calls, 1)
    }
}

private actor SleptSeconds {
    private(set) var value: TimeInterval = 0
    func add(_ seconds: TimeInterval) { value += seconds }
}

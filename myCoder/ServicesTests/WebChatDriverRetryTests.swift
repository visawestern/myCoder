import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Журнал строк повтора веб-пути: причина, остаток паузы и момент на
/// виртуальных часах. Общий для тестов веб-драйвера (книга, п. 1.2).
final class WebRetryReasonLog: Sendable {
    struct Entry: Equatable {
        let reason: WebVendorRetryReason?
        let remaining: TimeInterval
        let isCountdown: Bool
        let at: TimeInterval
    }

    private let entries = Mutex<[Entry]>([])
    private let now: @Sendable () -> TimeInterval

    /// - Input: источник времени (виртуальные часы теста); по умолчанию 0.
    init(now: @escaping @Sendable () -> TimeInterval = { 0 }) {
        self.now = now
    }

    /// - Input: строка повтора. - Output: нет.
    /// - What: запоминает причину, остаток и текущее время часов.
    /// - Dependencies: Mutex.
    func record(_ notice: RetryNotice) {
        let entry = Entry(reason: notice.error as? WebVendorRetryReason, remaining: notice.delaySeconds,
                          isCountdown: notice.isCountdown, at: now())
        entries.withLock { $0.append(entry) }
    }

    /// Все записи по порядку.
    var all: [Entry] { entries.withLock { $0 } }
    /// Причины первых строк каждой паузы (без обратного отсчёта).
    var reasons: [WebVendorRetryReason?] { all.filter { !$0.isCountdown }.map(\.reason) }
}

@MainActor
@Suite("WebChatDriver — паузы повторов на виртуальных часах (книга, п. 1.2)", .serialized)
struct WebChatDriverRetryTests {

    private func driver(_ bridge: WebChatDriverTests.FakeBridge) -> WebChatDriver {
        var result = WebChatDriver(
            bridge: bridge,
            executor: WebChatDriverTests.RecordingExecutor(),
            selectors: WebVendorSelectors(input: "textarea", sendButton: "button.send",
                                          responseContainer: "div.response", stopButton: "button.stop"),
            config: WebProviderConfig(vendor: .kimi, selectedModel: "K3", toolCallDelayMs: 0, acknowledgedToS: true),
            projectRoot: "/proj",
            accessLevel: .askBeforeChanges)
        result.injectModelAndEffortEnabled = false
        result.pollIntervalMs = 0
        result.stabilityChecks = 1
        result.retry.jitter = { 0 }
        return result
    }

    @Test("Пауза растёт до 300 с, статус сразу и каждые 5 с, после паузы строка снимается")
    func pausesAndCountdown() async throws {
        let clock = Mutex<TimeInterval>(0)
        let log = WebRetryReasonLog(now: { clock.withLock { $0 } })
        let resumes = Mutex<[TimeInterval]>([])
        var web = driver(WebChatDriverTests.FakeBridge(responses: []))
        web.retry.sleep = { step in clock.withLock { $0 += step } }
        web.retry.onStatus = { notice in log.record(notice) }
        web.retry.onResume = { resumes.withLock { $0.append(clock.withLock { $0 }) } }

        var delays: [TimeInterval] = []
        for attempt in 1...9 {
            delays.append(try await web.waitBeforeVendorRetry(.quotaExhausted, attempt: attempt))
        }

        #expect(delays == [5, 10, 20, 40, 80, 160, 300, 300, 300])
        #expect(delays.allSatisfy { $0 <= RequestRetryPolicy.maxDelaySeconds })
        #expect(clock.withLock { $0 } == delays.reduce(0, +))
        #expect(log.reasons == Array(repeating: .quotaExhausted, count: 9))
        // Внутри каждой паузы строки идут ровно через 5 с, остаток убывает на 5 с.
        var start: TimeInterval = 0
        for delay in delays {
            let pause = log.all.filter { $0.at >= start && $0.at < start + delay }
            #expect(pause.map(\.at) == stride(from: start, to: start + delay, by: 5).map { $0 })
            #expect(pause.map(\.remaining) == stride(from: delay, to: 0, by: -5).map { $0 })
            #expect(pause.first?.isCountdown == false)
            #expect(pause.dropFirst().allSatisfy { $0.isCountdown })
            start += delay
        }
        #expect(resumes.withLock { $0 } == delays.indices.map { delays[...$0].reduce(0, +) })
    }

    @Test("«Стоп» во время паузы прерывает её сразу: ни досыпания, ни снятия строки как после паузы")
    func cancelDuringPause() async {
        let steps = Mutex(0)
        let resumed = Mutex(false)
        var web = driver(WebChatDriverTests.FakeBridge(responses: []))
        web.retry.sleep = { _ in
            steps.withLock { $0 += 1 }
            withUnsafeCurrentTask { $0?.cancel() }
        }
        web.retry.onResume = { resumed.withLock { $0 = true } }
        let paused = web
        let task = Task { try await paused.waitBeforeVendorRetry(.overloaded, attempt: 7) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(steps.withLock { $0 } == 1)
        #expect(!resumed.withLock { $0 })
    }

    @Test("«Повторить сейчас» прерывает паузу до первого шага часов")
    func retryNowSkipsPause() async throws {
        let steps = Mutex(0)
        let signal = RetryNowSignal()
        signal.request()
        let log = WebRetryReasonLog()
        var web = driver(WebChatDriverTests.FakeBridge(responses: []))
        web.retry.retryNow = signal
        web.retry.sleep = { _ in steps.withLock { $0 += 1 } }
        web.retry.onStatus = { notice in log.record(notice) }

        let delay = try await web.waitBeforeVendorRetry(.emptyResponse, attempt: 3)

        #expect(delay == 20)
        #expect(steps.withLock { $0 } == 0)
        #expect(log.reasons == [.emptyResponse])
        #expect(!signal.consume())
    }

    @Test("Строка повтора веб-пути — общая: попытка, пауза и причина без потолка попыток")
    func noticeMatchesDirectProviders() async throws {
        let notices = Mutex<[String]>([])
        var web = driver(WebChatDriverTests.FakeBridge(responses: []))
        web.retry.sleep = { _ in }
        web.retry.onStatus = { notice in
            #expect(notice.maxAttempts == nil)
            #expect(notice.claimedReset == nil)
            notices.withLock { $0.append(notice.text) }
        }
        try await web.waitBeforeVendorRetry(.overloaded, attempt: 1)
        let first = try #require(notices.withLock { $0.first })
        #expect(first.contains(WebVendorRetryReason.overloaded.errorDescription ?? "—"))
        #expect(first.contains("5.0"))
    }

    @Test("runTurn: «Стоп» в паузе после пустого ответа завершает ход без новой отправки и без ошибки")
    func runTurnStopsDuringEmptyResponsePause() async {
        let placeholder = "The current content is empty, please regenerate."
        let bridge = WebChatDriverTests.FakeBridge(responses: [placeholder, "done"])
        var web = driver(bridge)
        web.retry.sleep = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let paused = web
        let recorded = Mutex<[WebChatEvent]>([])
        // Отдельная задача: отменяется ход, а не сам тест.
        await Task {
            await paused.runTurn(userMessage: "привет", isFirstMessage: false) { event in
                recorded.withLock { $0.append(event) }
            }
        }.value
        let events = recorded.withLock { $0 }

        #expect(!events.contains { if case .error = $0 { return true }; return false })
        #expect(!events.contains { if case .final = $0 { return true }; return false })
        #expect(!bridge.logicalTyped.contains { $0.contains("regenerate") })
    }
}

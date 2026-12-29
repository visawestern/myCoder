import Foundation
import Testing
@testable import myCoder

/// Ротация моделей (владелец 2026-12-13, п. 5; директива 2026-12-16, пп. 1.2
/// и 1.8 книги улучшений): лимит — сразу следующая модель; недоступная модель
/// проверяется каждые 5 минут, что бы ни заявлял провайдер; все недоступны —
/// ждём ближайшую проверку; ход сам не сдаётся, прекращает его только отмена.
///
/// Входы: ошибки и поддельные запросы в памяти. Выходы: решения ротации.
@Suite("Model rotation — limits, 5-minute checks, switching, never giving up")
struct ModelRotationTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let a = RotationTarget(providerID: "or", baseURL: "u", apiKey: nil, model: "a")
    private let b = RotationTarget(providerID: "or", baseURL: "u", apiKey: nil, model: "b")
    private let c = RotationTarget(providerID: "or", baseURL: "u", apiKey: nil, model: "c")

    /// Тестовые часы: пауза двигает время вместо сна.
    private final class Clock: @unchecked Sendable {
        let start: Date
        var sleeps: [TimeInterval] = []
        init(start: Date) { self.start = start }
        var now: Date { start.addingTimeInterval(sleeps.reduce(0, +)) }
    }

    /// - Input: часы. - Output: раннер ротации на подменённом времени без джиттера.
    /// - What: общий конструктор тестов. - Dependencies: `ModelRotationRunner`.
    private func runner(_ targets: [RotationTarget], store: ModelCooldownStore, clock: Clock) -> ModelRotationRunner {
        ModelRotationRunner(targets: targets, store: store,
                            now: { clock.now }, sleep: { clock.sleeps.append($0) }, jitter: { 0 })
    }

    @Test("Limits, transient failures, broken models and oversized requests are told apart")
    func classify() {
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 429, body: ""), now: now) == .limit(resetAt: nil))
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 403, body: "Insufficient credits"), now: now)
                == .limit(resetAt: nil))
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 400, body: #"{"code":"free_tier_limit"}"#), now: now)
                == .limit(resetAt: nil))
        #expect(ModelRotationLogic.classify(DirectChatError.quotaBlocked("quota"), now: now) == .limit(resetAt: nil))
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 503, body: ""), now: now) == .transient)
        // Ошибка внутри SSE при HTTP 200 приходит как 503 с текстом провайдера.
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 503, body: "service_unavailable"), now: now) == .transient)
        #expect(ModelRotationLogic.classify(DirectChatError.transport("x"), now: now) == .transient)
        #expect(ModelRotationLogic.classify(DirectChatError.emptyResponse, now: now) == .transient)
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 404, body: "no such model"), now: now) == .broken)
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 401, body: "bad key"), now: now) == .broken)
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 400, body: "No eligible deployment"), now: now)
                == .oversizedRequest)
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 400, body: "context_length_exceeded"), now: now)
                == .oversizedRequest)
    }

    @Test("Reset time comes from headers, OpenRouter, Google and plain text")
    func resetTimes() {
        #expect(ModelRotationLogic.resetDate(from: "x\n[retry-after: 120]", now: now) == now.addingTimeInterval(120))
        #expect(ModelRotationLogic.resetDate(from: #"{"X-RateLimit-Reset":"1800000600000"}"#, now: now)
                == Date(timeIntervalSince1970: 1_800_000_600))
        #expect(ModelRotationLogic.resetDate(from: #""retryDelay": "37s""#, now: now) == now.addingTimeInterval(37))
        #expect(ModelRotationLogic.resetDate(from: "Please try again in 5 minutes.", now: now) == now.addingTimeInterval(300))
        #expect(ModelRotationLogic.resetDate(from: "rate limited", now: now) == nil)
        #expect(ModelRotationLogic.retryAfterHeader(["Retry-After": "30"]) == "30")
        #expect(ModelRotationLogic.retryAfterHeader(["x-ratelimit-reset-requests": "1m30s"]) == "90")
        #expect(ModelRotationLogic.retryAfterHeader(["Content-Type": "json"]) == nil)
    }

    @Test("The provider's claimed reset is not trusted: the next check is always in 5 minutes")
    func recheckEveryFiveMinutes() {
        let fiveMinutes = now.addingTimeInterval(5 * 60)
        #expect(ModelRotationLogic.cooldownUntil(resetAt: nil, now: now) == fiveMinutes)
        #expect(ModelRotationLogic.cooldownUntil(resetAt: now.addingTimeInterval(40_000), now: now) == fiveMinutes)
        #expect(ModelRotationLogic.cooldownUntil(resetAt: now.addingTimeInterval(60), now: now) == fiveMinutes)
    }

    @Test("A limit switches to the next model at once; the claimed reset is kept only as a note")
    func switchOnLimit() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var events: [RotationEvent] = []
        var calls: [String] = []
        let outcome = try await runner([a, b], store: store, clock: clock).run(onEvent: { events.append($0) }) { target in
            calls.append(target.model)
            if target == a { throw DirectChatError.http(status: 429, body: "[retry-after: 40000]") }
            return "ok"
        }
        #expect(outcome.value == "ok")
        #expect(outcome.target == b)
        #expect(calls == ["a", "b"])
        #expect(events == [.claimedReset(target: a, at: now.addingTimeInterval(40_000)),
                           .switched(from: a, to: b, reason: .limit)])
        #expect(store.cooldown(for: a.key, now: now) == now.addingTimeInterval(5 * 60))
        #expect(store.claimedReset(for: a.key) == now.addingTimeInterval(40_000))
        // Через 5 минут, а не через 11 часов, следующий запрос снова идёт на a.
        let later = Clock(start: now.addingTimeInterval(5 * 60 + 1))
        let back = try await runner([a, b], store: store, clock: later).run(onEvent: { _ in }) { $0.model }
        #expect(back.target == a)
    }

    @Test("Direct adopts a new backup during backoff without moving the original recheck deadline")
    func backupAddedDuringBackoff() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var rotation = runner([a], store: store, clock: clock)
        rotation.currentTargets = { clock.sleeps.count >= 2 ? [a, b] : [a] }
        var delays: [TimeInterval] = []
        rotation.onSingleRetry = { if !$0.isCountdown { delays.append($0.delaySeconds) } }
        var calls: [String] = []
        var switches: [RotationSwitchReason] = []
        let result = try await rotation.run(onEvent: { event in
            if case .switched(_, _, let reason) = event { switches.append(reason) }
        }) { target in
            calls.append(target.model)
            if target == a && calls.count <= 2 { throw DirectChatError.http(status: 429, body: "") }
            return target.model
        }
        #expect(result.value == b.model)
        #expect(calls == ["a", "a", "b"])
        #expect(switches == [.limit])
        #expect(delays == [5, 10])
        #expect(clock.sleeps == [5, 5])
        #expect(store.cooldown(for: a.key, now: clock.now) == now.addingTimeInterval(305))
    }

    @Test("Direct retries a single model until success with no rotation cooldown")
    func soloBackoff() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var rotation = runner([a], store: store, clock: clock)
        var attempts: [Int] = []
        rotation.onSingleRetry = { if !$0.isCountdown { attempts.append($0.nextAttempt) } }
        var calls = 0
        let result = try await rotation.run(onEvent: { _ in }) { target in
            calls += 1
            if calls < 4 { throw DirectChatError.http(status: 401, body: "") }
            return target.model
        }
        #expect(result.value == a.model)
        #expect(attempts == [2, 3, 4])
        #expect(clock.now == now.addingTimeInterval(35))
        #expect(store.cooldown(for: a.key, now: clock.now) == nil)
    }

    @Test("A transient error is retried with a growing pause before switching")
    func transientRetries() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var calls: [String] = []
        let outcome = try await runner([a, b], store: store, clock: clock).run(onEvent: { _ in }) { target in
            calls.append(target.model)
            if target == a { throw DirectChatError.http(status: 500, body: "") }
            return 1
        }
        #expect(outcome.target == b)
        #expect(calls == ["a", "a", "a", "b"])
        #expect(clock.sleeps == [5, 10])
        #expect(store.cooldown(for: a.key, now: clock.now) != nil, "a is checked again in 5 minutes")
    }

    @Test("Every model limited: the turn waits for the 5-minute check and never gives up")
    func neverGivesUp() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var events: [RotationEvent] = []
        var calls = 0
        let outcome = try await runner([a, b], store: store, clock: clock).run(onEvent: { events.append($0) }) { target in
            calls += 1
            if calls <= 60 { throw DirectChatError.http(status: 429, body: "[retry-after: 40000]") }
            return target.model
        }
        #expect(outcome.value == "a")
        #expect(calls == 61)
        #expect(!clock.sleeps.isEmpty)
        #expect(clock.sleeps.allSatisfy { $0 <= 5 * 60 }, "no pause is longer than 5 minutes")
        #expect(events.contains(.waiting(until: now.addingTimeInterval(5 * 60))))
    }

    @Test("429 и 503 в ротации: видимый статус каждые пять секунд без сдвига срока проверки")
    func countdownAdvancesOnBothWaitPaths() async throws {
        let clock = Clock(start: now)
        var calls: [String] = []
        var times: [TimeInterval] = []
        var delays: [TimeInterval] = []
        var waiting: [String] = []
        let record: (RotationEvent) -> Void = { event in
            switch event {
            case .retrying(_, _, let remaining, _):
                delays.append(remaining)
            case .waiting(let deadline):
                #expect(deadline == clock.start.addingTimeInterval(300))
                waiting.append(RotatingChatTransport.note(for: event, now: clock.now))
            default:
                return
            }
            times.append(clock.now.timeIntervalSince(clock.start))
        }
        let rotation = runner([a, b], store: ModelCooldownStore(), clock: clock)
        let result = try await rotation.run(onEvent: record, onCountdown: record) { target in
            calls.append(target.model)
            switch calls.count {
            case 1, 4: throw DirectChatError.http(status: 429, body: "[retry-after: 86400]")
            case 2, 3: throw DirectChatError.http(status: 503, body: "busy")
            default: return "ok"
            }
        }
        #expect(result.target == a)
        #expect(calls == ["a", "b", "b", "b", "a"])
        #expect(delays == [5, 10, 5])
        #expect(times == (0..<60).map { TimeInterval($0 * 5) })
        #expect(Set(waiting).count == 57)
        #expect(clock.now.timeIntervalSince(now) == 300)
    }

    @Test("Повторить сейчас после пяти секунд общего ожидания проверяет приоритетную модель")
    func retryNowInterruptsAllModelsCooldown() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        let signal = RetryNowSignal()
        var rotation = runner([a, b], store: store, clock: clock)
        rotation.retryNow = signal
        var calls: [String] = []
        let result = try await rotation.run(onEvent: { _ in }, onCountdown: { _ in
            if clock.now == clock.start.addingTimeInterval(5) { signal.request() }
        }) { target in
            calls.append(target.model)
            if calls.count <= 2 { throw DirectChatError.http(status: 429, body: "quota") }
            return "ok"
        }
        #expect(result.target == a)
        #expect(calls == ["a", "b", "a"])
        #expect(clock.now.timeIntervalSince(now) == 5)
        #expect(store.cooldown(for: a.key, now: clock.now) == nil)
        #expect(store.cooldown(for: b.key, now: clock.now) != nil)
        #expect(!signal.consume())
    }

    @Test("Single-model countdown uses one retry ticket across its polling step")
    func singleModelCountdownKeepsTicket() async throws {
        let clock = Clock(start: now)
        let signal = RetryNowSignal()
        var rotation = runner([a], store: ModelCooldownStore(), clock: clock)
        rotation.retryNow = signal
        var secondTicket: UUID?
        rotation.onSingleRetry = { notice in
            guard notice.nextAttempt == 3 else { return }
            if notice.isCountdown {
                #expect(signal.requestableWaitID == secondTicket)
                if let ticket = secondTicket {
                    #expect(signal.request(inWait: ticket))
                    #expect(!signal.request(inWait: ticket))
                }
            } else {
                secondTicket = signal.requestableWaitID
                #expect(secondTicket != nil)
            }
        }
        var attempts = 0
        let outcome = try await rotation.run(onEvent: { _ in }) { _ in
            attempts += 1
            if attempts <= 2 { throw DirectChatError.http(status: 503, body: "synthetic busy") }
            return "ok"
        }
        #expect(outcome.value == "ok")
        #expect(attempts == 3)
        #expect(clock.now.timeIntervalSince(now) == 10)
        #expect(signal.requestableWaitID == nil)
        #expect(!signal.consume())
    }

    @Test("A refusing model (401/404) is checked again in 5 minutes, not dropped for the turn")
    func brokenIsRechecked() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var calls: [String] = []
        var keyFixed = false
        let outcome = try await runner([a, b, c], store: store, clock: clock).run(onEvent: { _ in }) { target in
            calls.append(target.model)
            switch target.model {
            case "a", "b": throw DirectChatError.http(status: 429, body: "")
            default:
                guard keyFixed else { keyFixed = true; throw DirectChatError.http(status: 401, body: "bad key") }
                return "c"
            }
        }
        #expect(outcome.value == "c")
        #expect(calls == ["a", "b", "c", "a", "b", "c"])
        #expect(clock.sleeps == [5 * 60])
    }

    @Test("A too-big request is resent smaller on the same model; with nothing to cut it waits for the check")
    func oversizedRequest() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var reductions = 0
        var events: [RotationEvent] = []
        var calls: [String] = []
        var rotation = runner([a, b], store: store, clock: clock)
        rotation.reduceRequest = { _ in reductions += 1; return reductions == 1 }
        let outcome = try await rotation.run(onEvent: { events.append($0) }) { target in
            calls.append(target.model)
            if target == a { throw DirectChatError.http(status: 400, body: "No eligible deployment") }
            return target.model
        }
        #expect(calls == ["a", "a", "b"])
        #expect(outcome.target == b)
        #expect(events.contains(.requestReduced(target: a)))
        #expect(ModelRotationLogic.reducedMaxTokens(ModelCallParameters(maxTokens: 200_000))?.maxTokens == 100_000)
        #expect(ModelRotationLogic.reducedMaxTokens(ModelCallParameters(maxTokens: 300))?.maxTokens == 256)
        #expect(ModelRotationLogic.reducedMaxTokens(ModelCallParameters(maxTokens: 256)) == nil)
        #expect(ModelRotationLogic.reducedMaxTokens(ModelCallParameters()) == nil)
    }

    @Test("Stop while waiting: no request after cancellation")
    func stopWhileWaiting() async {
        let store = ModelCooldownStore()
        var calls = 0
        let rotation = ModelRotationRunner(targets: [a], store: store, now: { Date() },
                                           sleep: { _ in throw CancellationError() }, jitter: { 0 })
        await #expect(throws: CancellationError.self) {
            _ = try await rotation.run(onEvent: { _ in }) { _ -> Int in
                calls += 1
                throw DirectChatError.http(status: 429, body: "")
            }
        }
        #expect(calls == 1)
    }

    @Test("Известные ошибки API обрабатываются без совета, retryable читается из JSON")
    func apiErrorsUseDeterministicPolicy() async throws {
        let hinted = DirectChatError.http(status: 400, body: #"{"error":{"retryable":true,"message":"busy"}}"#)
        #expect(ModelRotationLogic.classify(hinted) == .transient)
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 400, body: "context limit exceeded")) == .oversizedRequest)
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 400, body: #"{"retryable":false}"#)) == .broken)
        var rotation = runner([a, b], store: ModelCooldownStore(), clock: Clock(start: now))
        rotation.advisor = { _, _ in Issue.record("Совет не нужен"); return .switchModel }
        var calls: [String] = []
        _ = try await rotation.run(onEvent: { _ in }) { target in
            calls.append(target.model)
            if calls.count == 1 { throw hinted }
            if calls.count == 2 { throw DirectChatError.http(status: 503, body: "busy") }
            return 0
        }
        #expect(calls == ["a", "a", "a"])
    }

    @Test("The orchestrator can switch away from an unknown failure at once")
    func orchestratorSwitch() async throws {
        var rotation = runner([a, b], store: ModelCooldownStore(), clock: Clock(start: now))
        rotation.advisor = { _, _ in .switchModel }
        var calls: [String] = []
        _ = try await rotation.run(onEvent: { _ in }) { target in
            calls.append(target.model)
            if target == a { throw DirectChatError.http(status: 409, body: "unknown conflict") }
            return 0
        }
        #expect(calls == ["a", "b"])
        #expect(RotationAdviceParser.parse("SWITCH") == .switchModel)
        #expect(RotationAdviceParser.parse("retry.") == .retry)
        #expect(RotationAdviceParser.parse("maybe") == nil)
    }

    @Test("Лимит на сутки, восстановление в известный момент: ход возвращается на приоритетную не позже 300 с (п. 1.8)")
    func dayLongLimitReturnsWithinFiveMinutes() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        let recovery: TimeInterval = 700
        var events: [RotationEvent] = []
        var served: [(at: TimeInterval, model: String)] = []
        var previous: RotationTarget?
        // Запросы хода идут раз в минуту, каждый — отдельный прогон ротации.
        for _ in 0..<20 {
            var rotation = runner([a, b], store: store, clock: clock)
            rotation.previous = previous
            let outcome = try await rotation.run(onEvent: { events.append($0) }) { target -> String in
                let elapsed = clock.now.timeIntervalSince(clock.start)
                if target == a, elapsed < recovery {
                    throw DirectChatError.http(status: 429, body: "[retry-after: 86400]")
                }
                return target.model
            }
            served.append((clock.now.timeIntervalSince(clock.start), outcome.value))
            previous = outcome.target
            clock.sleeps.append(60)
        }
        let firstBack = try #require(served.first { $0.model == "a" })
        #expect(firstBack.at >= recovery && firstBack.at - recovery <= 300, "возврат за ≤ 300 с: \(firstBack.at)")
        #expect(served.drop { $0.model == "b" }.allSatisfy { $0.model == "a" }, "после возврата ход остаётся на a")
        #expect(events.filter { $0 == .switched(from: b, to: a, reason: .recovered) }.count == 1)
        #expect(events.contains(.checking(target: a)), "истёкшая пауза объявлена проверкой")
        // Проверка до восстановления не выдаётся за возврат.
        let checks = events.indices.filter { events[$0] == .checking(target: a) }
        let back = try #require(events.firstIndex(of: .switched(from: b, to: a, reason: .recovered)))
        #expect(checks.count == 3, "проверки в 300, 600 и 900 с: \(checks)")
        #expect(checks.allSatisfy { $0 < back }, "неудачные проверки и последняя — до объявления возврата")
        #expect(store.availability(for: a.key, now: clock.now) == .working)
        #expect(store.lastServedKey() == a.key)
    }

    @Test("Пауза кончилась, но модель не ответила: статус «ждёт проверки», а не «работает»")
    func expiredPauseIsCheckDue() {
        let store = ModelCooldownStore()
        store.setCooldown(a.key, until: now.addingTimeInterval(300), claimedReset: now.addingTimeInterval(86_400))
        #expect(store.availability(for: a.key, now: now)
                == .resting(until: now.addingTimeInterval(300), claimedReset: now.addingTimeInterval(86_400)))
        #expect(store.availability(for: a.key, now: now.addingTimeInterval(301)) == .checkDue(since: now.addingTimeInterval(300)))
        #expect(store.cooldown(for: a.key, now: now.addingTimeInterval(301)) == nil, "свободна для запроса")
        store.markWorking(a.key)
        #expect(store.availability(for: a.key, now: now.addingTimeInterval(301)) == .working)
        #expect(store.claimedReset(for: a.key) == nil)
        #expect(store.availability(for: b.key, now: now) == .working)
    }

    @Test("Резервная долго отвечает и падает, а приоритетная уже свободна: сразу на приоритетную, без паузы повтора")
    func longBackupRequestReturnsAtOnce() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var events: [RotationEvent] = []
        var calls: [String] = []
        store.setCooldown(a.key, until: now.addingTimeInterval(300))
        var rotation = runner([a, b], store: store, clock: clock)
        rotation.previous = b
        let outcome = try await rotation.run(onEvent: { events.append($0) }) { target -> String in
            calls.append(target.model)
            if target == b {
                clock.sleeps.append(320)   // ответ резервной шёл дольше паузы a
                throw DirectChatError.http(status: 503, body: "busy")
            }
            return target.model
        }
        #expect(outcome.target == a)
        #expect(calls == ["b", "a"])
        #expect(clock.sleeps == [320], "пауза повтора резервной не нужна")
        #expect(!events.contains { if case .retrying = $0 { return true }; return false })
        #expect(events.last == .switched(from: b, to: a, reason: .recovered))
    }

    @Test("Резервная в повторах: пауза повтора не дольше паузы приоритетной")
    func backupRetryPauseIsCappedByPrimaryCheck() async throws {
        let store = ModelCooldownStore()
        let clock = Clock(start: now)
        var calls: [String] = []
        store.setCooldown(a.key, until: now.addingTimeInterval(300))
        var rotation = runner([a, b], store: store, clock: clock)
        rotation.previous = b
        let outcome = try await rotation.run(onEvent: { _ in }) { target -> String in
            calls.append(target.model)
            if target == b {
                clock.sleeps.append(297)
                throw DirectChatError.http(status: 503, body: "busy")
            }
            return target.model
        }
        #expect(outcome.target == a)
        #expect(calls == ["b", "a"])
        #expect(clock.sleeps == [297, 3], "пауза 5 с урезана до проверки a через 3 с")
        #expect(clock.now.timeIntervalSince(now) == 300)
    }

    @Test("Сотни неудач с заявленным сбросом через сутки: ожидание продолжается, пауза не длиннее 5 минут")
    func hundredsOfFailuresKeepWaiting() async throws {
        let clock = Clock(start: now)
        var calls = 0
        let outcome = try await runner([a, b, c], store: ModelCooldownStore(), clock: clock)
            .run(onEvent: { _ in }) { target -> String in
                calls += 1
                switch calls % 3 {
                case 0: throw DirectChatError.http(status: 429, body: "[retry-after: 86400]")
                case 1: throw DirectChatError.http(status: 401, body: "bad key")
                default:
                    if calls < 600 { throw DirectChatError.http(status: 403, body: "Insufficient credits") }
                    return target.model
                }
            }
        #expect(calls >= 600)
        #expect(!outcome.value.isEmpty)
        #expect(clock.sleeps.allSatisfy { $0 <= 300 }, "ни одна пауза не длиннее 5 минут")
        #expect(clock.now.timeIntervalSince(now) > 86_400 / 2, "ход ждал больше полусуток и не сдался")
    }

    @Test("The list keeps the turn's model first and drops repeats")
    func targetList() {
        #expect(ModelRotationRunner.targets(primary: a, rotation: [b, a, b]) == [a, b])
    }
}

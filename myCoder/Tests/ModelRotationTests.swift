import Foundation
import Testing
@testable import myCoder

/// Ротация моделей (владелец 2026-12-13, п. 5): лимит — сразу следующая
/// модель; время сброса — от провайдера, иначе проверка через 30 минут; все
/// в лимите — ждём ближайший сброс; первая модель возвращается после сброса.
///
/// Входы: ошибки и поддельные запросы в памяти. Выходы: решения ротации.
@Suite("Model rotation — limits, resets, switching, waiting")
struct ModelRotationTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let a = RotationTarget(providerID: "or", baseURL: "u", apiKey: nil, model: "a")
    private let b = RotationTarget(providerID: "or", baseURL: "u", apiKey: nil, model: "b")

    /// Тестовая пауза: копит длительности вместо сна.
    private final class Sleeps: @unchecked Sendable {
        var values: [TimeInterval] = []
    }

    @Test("Limits, transient failures and broken models are told apart")
    func classify() {
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 429, body: ""), now: now) == .limit(resetAt: nil))
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 403, body: "Insufficient credits"), now: now)
                == .limit(resetAt: nil))
        #expect(ModelRotationLogic.classify(DirectChatError.quotaBlocked("quota"), now: now) == .limit(resetAt: nil))
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 503, body: ""), now: now) == .transient)
        #expect(ModelRotationLogic.classify(DirectChatError.transport("x"), now: now) == .transient)
        #expect(ModelRotationLogic.classify(DirectChatError.http(status: 404, body: "no such model"), now: now) == .broken)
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

    @Test("Without a reset time the model is checked again in 30 minutes")
    func defaultRecheck() {
        #expect(ModelRotationLogic.cooldownUntil(resetAt: nil, now: now) == now.addingTimeInterval(30 * 60))
        #expect(ModelRotationLogic.cooldownUntil(resetAt: now.addingTimeInterval(60), now: now) == now.addingTimeInterval(60))
    }

    @Test("A limit switches to the next model at once and says so")
    func switchOnLimit() async throws {
        let store = ModelCooldownStore()
        let fixed = now
        let runner = ModelRotationRunner(targets: [a, b], store: store, now: { fixed }, sleep: { _ in })
        var events: [RotationEvent] = []
        var calls: [String] = []
        let outcome = try await runner.run(onEvent: { events.append($0) }) { target in
            calls.append(target.model)
            if target == a { throw DirectChatError.http(status: 429, body: "") }
            return "ok"
        }
        #expect(outcome.value == "ok")
        #expect(outcome.target == b)
        #expect(calls == ["a", "b"])
        #expect(events == [.switched(from: a, to: b, reason: .limit)])
        #expect(store.cooldown(for: a.key, now: fixed) == fixed.addingTimeInterval(30 * 60))
        // The next turn starts on b; after the reset it is back on a.
        #expect(store.cooldown(for: a.key, now: fixed.addingTimeInterval(31 * 60)) == nil)
    }

    @Test("A transient error is retried before switching")
    func transientRetries() async throws {
        let store = ModelCooldownStore()
        let runner = ModelRotationRunner(targets: [a, b], store: store, now: { Date() }, sleep: { _ in })
        var calls: [String] = []
        let outcome = try await runner.run(onEvent: { _ in }) { target in
            calls.append(target.model)
            if target == a { throw DirectChatError.http(status: 500, body: "") }
            return 1
        }
        #expect(outcome.target == b)
        #expect(calls == ["a", "a", "a", "b"])
    }

    @Test("When every model is limited, the turn waits for the nearest reset")
    func waitsForReset() async throws {
        let store = ModelCooldownStore()
        let clock = Sleeps()
        let start = now
        let runner = ModelRotationRunner(
            targets: [a, b], store: store,
            now: { start.addingTimeInterval(clock.values.reduce(0, +)) },
            sleep: { clock.values.append($0) }
        )
        var events: [RotationEvent] = []
        var calls = 0
        let outcome = try await runner.run(onEvent: { events.append($0) }) { target in
            calls += 1
            if calls <= 2 { throw DirectChatError.http(status: 429, body: "[retry-after: \(target == a ? 600 : 900)]") }
            return target.model
        }
        #expect(outcome.value == "a")
        #expect(clock.values == [600])
        #expect(events.contains(.waiting(until: start.addingTimeInterval(600))))
    }

    @Test("The orchestrator can switch away from a model at once")
    func orchestratorSwitch() async throws {
        var runner = ModelRotationRunner(targets: [a, b], store: ModelCooldownStore(), sleep: { _ in })
        runner.advisor = { _, _ in .switchModel }
        var calls: [String] = []
        _ = try await runner.run(onEvent: { _ in }) { target in
            calls.append(target.model)
            if target == a { throw DirectChatError.http(status: 500, body: "") }
            return 0
        }
        #expect(calls == ["a", "b"])
        #expect(RotationAdviceParser.parse("SWITCH") == .switchModel)
        #expect(RotationAdviceParser.parse("retry.") == .retry)
        #expect(RotationAdviceParser.parse("maybe") == nil)
    }

    @Test("The list keeps the turn's model first and drops repeats")
    func targetList() {
        #expect(ModelRotationRunner.targets(primary: a, rotation: [b, a, b]) == [a, b])
    }
}

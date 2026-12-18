import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging
/// Cooldowns of limited models. Shared between turns: the next turn starts on
/// a free model, and the first model comes back once its cooldown has passed.
/// Состояние под одним `Mutex` (книга, п. 4.2): класс `Sendable` без `@unchecked`.
package final class ModelCooldownStore: Sendable {

    private struct State: Sendable {
        var until: [String: Date] = [:]
        var claimed: [String: Date] = [:]
    }

    package init() {}
    package static let shared = ModelCooldownStore()
    private let state = Mutex(State())

    /// - Input: ключ модели, время. - Output: до какого времени модель отдыхает, nil — свободна.
    /// - What: прошедший срок снимается сам, чтение и снятие — одна секция.
    /// - Dependencies: `Mutex`.
    package func cooldown(for key: String, now: Date) -> Date? {
        state.withLock { state in
            guard let date = state.until[key] else { return nil }
            if date <= now { state.until[key] = nil; return nil }
            return date
        }
    }

    /// - Input: ключ модели, время следующей проверки, заявленный
    ///   провайдером сброс (справка). - Output: нет.
    /// - What: запоминает лимит модели; заявленный сброс хранится только для
    ///   статуса и на время проверки не влияет. - Dependencies: `Mutex`.
    package func setCooldown(_ key: String, until date: Date, claimedReset: Date? = nil) {
        state.withLock { state in
            state.until[key] = date
            state.claimed[key] = claimedReset
        }
    }

    /// - Input: ключ модели. - Output: заявленный провайдером сброс или nil.
    /// - What: справка для статуса «провайдер: сброс через N (не используется)».
    /// - Dependencies: `Mutex`.
    package func claimedReset(for key: String) -> Date? {
        state.withLock { $0.claimed[key] }
    }

    /// - Input: нет. - Output: нет.
    /// - What: сброс всех лимитов (тесты). - Dependencies: `Mutex`.
    package func reset() {
        state.withLock { state in
            state.until.removeAll()
            state.claimed.removeAll()
        }
    }
}

/// What the orchestrator says about a failing model.
package enum RotationAdvice: Equatable {
    case retry
    case switchModel
}

/// Why the turn moved to another model.
package enum RotationSwitchReason: Equatable {
    case limit
    case failing
    case broken
}

/// What the rotation tells the chat.
package enum RotationEvent: Equatable {
    case switched(from: RotationTarget, to: RotationTarget, reason: RotationSwitchReason)
    /// Every model is unavailable; the next check is at `until` (≤ 5 minutes).
    case waiting(until: Date)
    /// The provider claimed a reset time; it is shown, not used.
    case claimedReset(target: RotationTarget, at: Date)
    /// The provider rejected a too-big request; it is resent smaller.
    case requestReduced(target: RotationTarget)
    /// A transient failure; the same model is tried again after `delay`.
    case retrying(target: RotationTarget, attempt: Int, delay: TimeInterval, error: String)
}

/// Runs one request with rotation over an ordered list of models.
///
/// Directive 2026-12-16 (book items 1.2 and 1.8): the runner never gives up
/// by itself. A limited, failing or refusing model is checked again every
/// 5 minutes; when no model is free, the runner waits for the nearest check.
/// Only cancellation («Stop», quitting the app) ends the loop.
package struct ModelRotationRunner {
    package let targets: [RotationTarget]
    package var store: ModelCooldownStore = .shared
    package var now: @Sendable () -> Date = { Date() }
    package var sleep: @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep
    /// Кнопка «Повторить сейчас» прерывает ожидание следующей проверки (п. 1.2).
    package var retryNow: RetryNowSignal?
    /// Jitter source in −1…1 (tests pass 0).
    package var jitter: @Sendable () -> Double = RequestRetryPolicy.defaultJitter
    /// Orchestrator mode: reads the error and says retry or switch.
    package var advisor: ((RotationTarget, String) async -> RotationAdvice?)?
    /// Fixes a too-big request for the model; true — the next request differs.
    package var reduceRequest: ((RotationTarget) -> Bool)?

    package init(targets: [RotationTarget], store: ModelCooldownStore = .shared, now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep, jitter: @escaping @Sendable () -> Double = RequestRetryPolicy.defaultJitter, advisor: ((RotationTarget, String) async -> RotationAdvice?)? = nil) {
        self.targets = targets
        self.store = store
        self.now = now
        self.sleep = sleep
        self.jitter = jitter
        self.advisor = advisor
    }

    /// - Input: первая модель и список ротации. - Output: список без повторов.
    /// - What: первая модель всегда первой. - Dependencies: `RotationTarget.key`.
    package static func targets(primary: RotationTarget, rotation: [RotationTarget]) -> [RotationTarget] {
        var seen: Set<String> = []
        return ([primary] + rotation).filter { seen.insert($0.key).inserted }
    }

    /// Sends with rotation: a limit switches to the next model at once, a
    /// transient failure is retried a few times first, a refusing model is
    /// checked again in 5 minutes; when no model is free, waits for the
    /// nearest check. Never ends by itself.
    ///
    /// - Input: события, необязательное обновление статуса каждые 5 с и операция над моделью.
    /// - Output: результат и модель, на которой он получен.
    /// - What: каждый раз берёт первую свободную модель списка — так
    ///   приоритетная возвращается через ≤ 5 минут после восстановления.
    ///   Цикл прекращает только отмена задачи («Стоп», выход из программы).
    /// - Dependencies: `ModelRotationLogic`, `ModelCooldownStore`, `RequestRetryPolicy`.
    package func run<T>(onEvent: (RotationEvent) -> Void,
                onCountdown: ((RotationEvent) -> Void)? = nil,
                operation: (RotationTarget) async throws -> T) async throws -> (value: T, target: RotationTarget) {
        guard !targets.isEmpty else { throw DirectChatError.transport("model rotation: empty model list") }
        var failures: [String: Int] = [:]
        var current: RotationTarget?
        var reason = RotationSwitchReason.limit
        while true {
            try Task.checkCancellation()
            let time = now()
            guard let target = targets.first(where: { store.cooldown(for: $0.key, now: time) == nil }) else {
                let earliest = targets.compactMap { store.cooldown(for: $0.key, now: time) }.min()
                    ?? time.addingTimeInterval(ModelRotationLogic.recheckInterval)
                let wait = min(max(earliest.timeIntervalSince(time), 1), ModelRotationLogic.recheckInterval)
                let waiting = RotationEvent.waiting(until: time.addingTimeInterval(wait))
                onEvent(waiting)
                let retryRequested = try await RequestRetryPolicy.sleep(
                    wait, retryNow: retryNow, sleep: sleep,
                    onCountdown: onCountdown.map { emit in { _ in emit(waiting) } })
                if retryRequested, let primary = targets.first {
                    try Task.checkCancellation()
                    // Без досрочной проверки цикл сразу вернулся бы в ожидание.
                    // Сроки остальных моделей и их сведения о квоте сохраняются.
                    store.setCooldown(primary.key, until: now())
                }
                continue
            }
            if let previous = current, previous != target {
                onEvent(.switched(from: previous, to: target, reason: reason))
            }
            current = target
            do {
                return (try await operation(target), target)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                reason = try await handle(error, target: target, failures: &failures,
                                          onEvent: onEvent, onCountdown: onCountdown)
            }
        }
    }

    /// - Input: ошибка, модель, счётчики, колбэк событий.
    /// - Output: причина на случай смены модели.
    /// - What: лимит — проверка через 5 минут (заявленный сброс — справка);
    ///   слишком большой запрос — исправить и повторить; временный сбой —
    ///   повтор с растущей паузой, после нескольких — проверка через 5 минут;
    ///   отказ модели — проверка через 5 минут. Оркестратор (если есть) может
    ///   сказать «повторить» или «переключить». Отмена во время паузы
    ///   пробрасывается.
    /// - Dependencies: `ModelRotationLogic.classify/cooldownUntil`, `advisor`, `reduceRequest`.
    private func handle(_ error: Error,
                        target: RotationTarget,
                        failures: inout [String: Int],
                        onEvent: (RotationEvent) -> Void,
                        onCountdown: ((RotationEvent) -> Void)?) async throws -> RotationSwitchReason {
        let time = now()
        let kind = ModelRotationLogic.classify(error, now: time)
        switch kind {
        case .limit(let resetAt):
            if let resetAt { onEvent(.claimedReset(target: target, at: resetAt)) }
            rest(target, time: time, claimedReset: resetAt, failures: &failures)
            return .limit
        case .oversizedRequest where reduceRequest?(target) == true:
            onEvent(.requestReduced(target: target))
            return .failing
        case .transient, .broken, .oversizedRequest:
            let count = (failures[target.key] ?? 0) + 1
            failures[target.key] = count
            let advice = await advisor?(target, error.localizedDescription)
            let deterministicRetry = kind == .transient && count < ModelRotationLogic.transientRetries
            let retry = count < ModelRotationLogic.transientRetries * 2 && (advice.map { $0 == .retry } ?? deterministicRetry)
            if retry {
                let delay = RequestRetryPolicy.jittered(RequestRetryPolicy.delayBeforeRetry(attempt: count), unit: jitter())
                let message = ChatConsoleLog.shortError(error)
                let retry: (TimeInterval) -> RotationEvent = { remaining in
                    .retrying(target: target, attempt: count + 1, delay: remaining, error: message)
                }
                onEvent(retry(delay))
                try await RequestRetryPolicy.sleep(
                    delay, retryNow: retryNow, sleep: sleep,
                    onCountdown: onCountdown.map { emit in { remaining in emit(retry(remaining)) } })
                return .failing
            }
            rest(target, time: time, claimedReset: nil, failures: &failures)
            return kind == .transient ? .failing : .broken
        }
    }

    /// - Input: модель, время, заявленный сброс, счётчики.
    /// - Output: нет.
    /// - What: модель отдыхает до 5-минутной проверки, счётчик сбоев обнулён,
    ///   чтобы после проверки ей снова дали несколько попыток.
    /// - Dependencies: `ModelCooldownStore`, `ModelRotationLogic.cooldownUntil`.
    private func rest(_ target: RotationTarget, time: Date, claimedReset: Date?, failures: inout [String: Int]) {
        store.setCooldown(target.key, until: ModelRotationLogic.cooldownUntil(resetAt: claimedReset, now: time),
                          claimedReset: claimedReset)
        failures[target.key] = nil
    }
}

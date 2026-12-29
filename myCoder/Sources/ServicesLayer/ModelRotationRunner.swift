import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging
/// Доступность модели в ротации (книга, п. 1.8): срок паузы и момент, когда
/// модель снова ответила, — разные события. Пока истёкшая пауза не
/// подтверждена ответом, модель «ждёт проверки», а не «работает».
package enum ModelAvailability: Equatable, Sendable {
    /// Лимита не было или модель уже ответила после него.
    case working
    /// Модель отдыхает до `until`; `claimedReset` — заявленный провайдером сброс (справка).
    case resting(until: Date, claimedReset: Date?)
    /// Пауза кончилась в `since`; следующий запрос на эту модель её проверит.
    case checkDue(since: Date)
}

/// Причина паузы без сохранения тела ошибки или реквизитов доступа.
package enum ModelCooldownReason: Equatable, Sendable {
    case credentialsRejected
    case notFound
    case rateLimited
    case unavailable
}

/// Cooldowns of limited models. Shared between turns: the next turn starts on
/// a free model, and the first model comes back once its cooldown has passed.
/// Состояние под одним `Mutex` (книга, п. 4.2): класс `Sendable` без `@unchecked`.
/// Истёкшая пауза не стирается сама: запись живёт до ответа модели
/// (`markWorking`), чтобы статус отличал «пауза кончилась» от «работает».
package final class ModelCooldownStore: Sendable {

    private struct State: Sendable {
        var until: [String: Date] = [:]
        var claimed: [String: Date] = [:]
        var reasons: [String: ModelCooldownReason] = [:]
        var lastServed: String?
    }

    /// Одно хранилище пауз на `AppEnvironment` (книга, п. 3.4): паузы
    /// переживают ход, но не делятся между движками и тестами.
    package init() {}
    private let state = Mutex(State())

    /// - Input: ключ модели, время. - Output: до какого времени модель отдыхает, nil — свободна.
    /// - What: только чтение: истёкшая пауза даёт nil, но запись остаётся до
    ///   подтверждения ответом (`availability` вернёт `.checkDue`).
    /// - Dependencies: `Mutex`.
    package func cooldown(for key: String, now: Date) -> Date? {
        state.withLock { state in
            guard let date = state.until[key], date > now else { return nil }
            return date
        }
    }

    /// - Input: ключ модели, время. - Output: доступность модели.
    /// - What: «работает», «отдыхает до…» или «пауза кончилась, ждёт проверки».
    /// - Dependencies: `Mutex`.
    package func availability(for key: String, now: Date) -> ModelAvailability {
        state.withLock { state in
            guard let date = state.until[key] else { return .working }
            return date > now ? .resting(until: date, claimedReset: state.claimed[key]) : .checkDue(since: date)
        }
    }

    /// - Input: ключ модели, время следующей проверки, заявленный
    ///   провайдером сброс (справка). - Output: нет.
    /// - What: запоминает лимит модели; заявленный сброс хранится только для
    ///   статуса и на время проверки не влияет. - Dependencies: `Mutex`.
    package func setCooldown(_ key: String, until date: Date, claimedReset: Date? = nil,
                             reason: ModelCooldownReason = .rateLimited) {
        state.withLock { state in
            state.until[key] = date
            state.claimed[key] = claimedReset
            state.reasons[key] = reason
        }
    }

    /// - Input: ключ модели. - Output: причина последней неснятой паузы.
    /// - What: различает отказ ключа, отсутствие модели и исчерпание квоты.
    /// - Dependencies: Mutex.
    package func cooldownReason(for key: String) -> ModelCooldownReason? {
        state.withLock { $0.reasons[key] }
    }

    /// - Input: ключ модели, ответившей на запрос. - Output: нет.
    /// - What: модель подтвердила работу: пауза и заявленный сброс снимаются,
    ///   модель запоминается как последняя ответившая. - Dependencies: `Mutex`.
    package func markWorking(_ key: String) {
        state.withLock { state in
            state.until[key] = nil
            state.claimed[key] = nil
            state.reasons[key] = nil
            state.lastServed = key
        }
    }

    /// - Input: нет. - Output: ключ последней ответившей модели или nil.
    /// - What: статус строки «отвечает сейчас» в панели ротации. - Dependencies: `Mutex`.
    package func lastServedKey() -> String? {
        state.withLock { $0.lastServed }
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
            state.reasons.removeAll()
            state.lastServed = nil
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
    /// Приоритетная модель снова ответила: ход вернулся на неё с резервной (п. 1.8).
    case recovered
    /// Изменился приоритет рабочей модели между запросами.
    case priority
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
    /// The model's pause is over; this request checks whether it works again.
    case checking(target: RotationTarget)
}

/// Runs one request with rotation over an ordered list of models.
///
/// Directive 2026-12-16 (book items 1.2 and 1.8): the runner never gives up
/// by itself. A limited, failing or refusing model is checked again every
/// 5 minutes; when no model is free, the runner waits for the nearest check.
/// Cancellation ends the loop; a locally invalidated route is also terminal.
package struct ModelRotationRunner {
    package let targets: [RotationTarget]
    package var currentTargets: (@MainActor () -> [RotationTarget])?
    /// Direct uses the unlimited request retry schedule while no backup is configured.
    package var onSingleRetry: ((RetryNotice) -> Void)?
    package var store: ModelCooldownStore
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
    /// Модель, ответившая на прошлый запрос того же хода (п. 1.8): с неё
    /// считается смена, так что возврат на приоритетную виден и между запросами.
    package var previous: RotationTarget?

    package init(targets: [RotationTarget], store: ModelCooldownStore, now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep, jitter: @escaping @Sendable () -> Double = RequestRetryPolicy.defaultJitter, advisor: ((RotationTarget, String) async -> RotationAdvice?)? = nil) {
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

    /// - Input: исходный маршрут и актуальная настройка ротации.
    /// - Output: неизменная первая модель и резервы без повторов.
    /// - What: очищенный список не возвращает старые резервные модели.
    /// - Dependencies: currentTargets, targets(primary:rotation:).
    package func activeTargets() async -> [RotationTarget] {
        guard let currentTargets, let primary = targets.first else { return targets }
        return Self.targets(primary: primary, rotation: await currentTargets())
    }

    /// Sends with rotation: a limit switches to the next model at once, a
    /// transient failure is retried a few times first, a refusing model is
    /// checked again in 5 minutes; when no model is free, waits for the
    /// nearest check. Never ends by itself.
    ///
    /// - Input: события, необязательное обновление статуса каждые 5 с и операция над моделью.
    /// - Output: результат и модель, на которой он получен.
    /// - What: каждый раз берёт первую свободную модель списка — так
    ///   приоритетная возвращается через ≤ 5 минут после восстановления, в том
    ///   числе когда резервная занята повторами. Модель с истёкшей паузой
    ///   объявляется «на проверке», возврат на неё — только после её ответа;
    ///   ответ снимает паузу (`markWorking`). Идущий ответ резервной не
    ///   прерывается: возврат происходит со следующим запросом хода.
    ///   Цикл прекращает только отмена задачи («Стоп», выход из программы).
    /// - Dependencies: `ModelRotationLogic`, `ModelCooldownStore`, `RequestRetryPolicy`.
    package func run<T>(onEvent: (RotationEvent) -> Void,
                onCountdown: ((RotationEvent) -> Void)? = nil,
                operation: (RotationTarget) async throws -> T) async throws -> (value: T, target: RotationTarget) {
        guard !targets.isEmpty else { throw DirectChatError.transport("model rotation: empty model list") }
        var failures: [String: Int] = [:]
        var current: RotationTarget?
        // Резервная модель, с которой ход пошёл на приоритетную; возврат
        // объявляется, когда приоритетная ответит.
        var returning: RotationTarget?
        var reason = RotationSwitchReason.limit
        var lastCheck: [String: Date] = [:]
        while true {
            try Task.checkCancellation()
            let targets = await activeTargets()
            try Task.checkCancellation()
            let time = now()
            guard let target = targets.first(where: { store.cooldown(for: $0.key, now: time) == nil }) else {
                let earliest = targets.compactMap { store.cooldown(for: $0.key, now: time) }.min()
                    ?? time.addingTimeInterval(ModelRotationLogic.recheckInterval)
                let wait = min(max(earliest.timeIntervalSince(time), 0), ModelRotationLogic.recheckInterval)
                let waiting = RotationEvent.waiting(until: time.addingTimeInterval(wait))
                onEvent(waiting)
                // Перечитываем живой список на каждом такте статуса. Срок
                // проверки остаётся абсолютным даже при задержке планировщика.
                let interval = currentTargets == nil ? wait : min(wait, RequestRetryPolicy.countdownTickSeconds)
                let retryRequested = try await RequestRetryPolicy.sleep(
                    interval, retryNow: retryNow, sleep: sleep,
                    onCountdown: onCountdown.map { emit in { _ in emit(waiting) } })
                if retryRequested, let primary = targets.first {
                    try Task.checkCancellation()
                    // Без досрочной проверки цикл сразу вернулся бы в ожидание.
                    // Сроки остальных моделей и их сведения о квоте сохраняются.
                    store.setCooldown(primary.key, until: now(), claimedReset: store.claimedReset(for: primary.key),
                                      reason: store.cooldownReason(for: primary.key) ?? .unavailable)
                }
                continue
            }
            let availability = store.availability(for: target.key, now: time)
            if case .checkDue(let since) = availability, lastCheck[target.key] != since {
                lastCheck[target.key] = since
                onEvent(.checking(target: target))
            }
            // Смену вниз объявляем сразу, возврат наверх — только когда
            // приоритетная модель ответила: проверка ещё не смена (п. 1.8).
            if let from = current ?? previous, from != target {
                if current == nil || isAbove(target, from, in: targets) {
                    returning = returning ?? from
                } else {
                    returning = nil
                    onEvent(.switched(from: from, to: target, reason: reason))
                }
            }
            current = target
            do {
                let value = try await operation(target)
                store.markWorking(target.key)
                if let returning, returning != target {
                    onEvent(.switched(from: returning, to: target, reason: availability == .working ? .priority : .recovered))
                }
                return (value, target)
            } catch {
                if !RequestRetryPolicy.isRetryable(error) || Task.isCancelled { throw error }
                reason = try await handle(error, target: target, failures: &failures,
                                          onEvent: onEvent, onCountdown: onCountdown)
            }
        }
    }

    /// - Input: две модели. - Output: true, если первая стоит в списке выше второй.
    /// - What: модель вне списка (прошлый ход на другом наборе) выше не считается.
    /// - Dependencies: `targets`.
    private func isAbove(_ upper: RotationTarget, _ lower: RotationTarget, in targets: [RotationTarget]) -> Bool {
        guard let upperIndex = targets.firstIndex(of: upper),
              let lowerIndex = targets.firstIndex(of: lower) else { return false }
        return upperIndex < lowerIndex
    }

    /// - Input: ошибка, модель, счётчики, колбэк событий.
    /// - Output: причина на случай смены модели.
    /// - What: лимит — проверка через 5 минут (заявленный сброс — справка);
    ///   слишком большой запрос — исправить и повторить; временный сбой —
    ///   повтор с растущей паузой (не дольше паузы модели выше по списку, а если
    ///   та уже свободна — сразу на неё), после нескольких — проверка через 5 минут;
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
        if let onSingleRetry, target == targets.first, await activeTargets().count == 1 {
            let count = (failures[target.key] ?? 0) + 1
            failures[target.key] = count
            let reduced = kind == .oversizedRequest && reduceRequest?(target) == true
            if reduced { onEvent(.requestReduced(target: target)) }
            let addedBackup = try await waitForSingleRetry(error, attempt: count, since: time, status: onSingleRetry)
            if !addedBackup || reduced || kind == .transient { return .failing }
            // Apply the original refusal or limit to this model without sending it another POST.
        }
        let reason: ModelCooldownReason
        switch error as? DirectChatError {
        case .http(401, _): reason = .credentialsRejected
        case .http(403, _):
            // Some providers use 403 for exhausted quota as well as rejected
            // permissions. Keep the status aligned with the rotation decision.
            if case .limit = kind { reason = .rateLimited } else { reason = .credentialsRejected }
        case .http(404, _): reason = .notFound
        default:
            if case .limit = kind { reason = .rateLimited } else { reason = .unavailable }
        }
        switch kind {
        case .limit(let resetAt):
            if let resetAt { onEvent(.claimedReset(target: target, at: resetAt)) }
            rest(target, time: time, claimedReset: resetAt, reason: reason, failures: &failures)
            return .limit
        case .oversizedRequest where reduceRequest?(target) == true:
            onEvent(.requestReduced(target: target))
            return .failing
        case .transient, .broken, .oversizedRequest:
            let count = (failures[target.key] ?? 0) + 1
            failures[target.key] = count
            let advice = ModelRotationLogic.needsAdvice(error) ? await advisor?(target, error.localizedDescription) : nil
            let deterministicRetry = kind == .transient && count < ModelRotationLogic.transientRetries
            let retry = count < ModelRotationLogic.transientRetries * 2 && (advice.map { $0 == .retry } ?? deterministicRetry)
            if retry {
                // Пока резервная модель сбоит, приоритетная могла освободиться:
                // тогда без паузы идём на неё, иначе пауза не дольше её проверки.
                let targets = await activeTargets()
                guard targets.contains(target) else { return .failing }
                let above = targets.prefix { $0 != target }
                if above.contains(where: { store.cooldown(for: $0.key, now: time) == nil }) { return .failing }
                var delay = RequestRetryPolicy.jittered(RequestRetryPolicy.delayBeforeRetry(attempt: count), unit: jitter())
                if let check = above.compactMap({ store.cooldown(for: $0.key, now: time) }).min() {
                    delay = min(delay, max(check.timeIntervalSince(time), 1))
                }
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
            rest(target, time: time, claimedReset: nil, reason: reason, failures: &failures)
            return kind == .transient ? .failing : .broken
        }
    }

    /// - Input: модель, время, заявленный сброс, счётчики.
    /// - Output: нет.
    /// - What: модель отдыхает до 5-минутной проверки, счётчик сбоев обнулён,
    ///   чтобы после проверки ей снова дали несколько попыток.
    /// - Dependencies: `ModelCooldownStore`, `ModelRotationLogic.cooldownUntil`.
    private func rest(_ target: RotationTarget, time: Date, claimedReset: Date?,
                      reason: ModelCooldownReason, failures: inout [String: Int]) {
        store.setCooldown(target.key, until: ModelRotationLogic.cooldownUntil(resetAt: claimedReset, now: time),
                          claimedReset: claimedReset, reason: reason)
        failures[target.key] = nil
    }

    /// - Input: the failed single-model attempt and its status sink.
    /// - Output: true if a backup was added before the retry.
    /// - What: refresh the order on the existing countdown ticks without resetting the retry deadline.
    /// - Dependencies: RequestRetryPolicy, activeTargets, retryNow.
    private func waitForSingleRetry(_ error: Error, attempt: Int, since start: Date,
                                    status: (RetryNotice) -> Void) async throws -> Bool {
        let delay = RequestRetryPolicy.jittered(RequestRetryPolicy.delayBeforeRetry(attempt: attempt), unit: jitter())
        let notice = RetryNotice(nextAttempt: attempt + 1, maxAttempts: nil,
                                 delaySeconds: delay, error: error, now: start)
        var remaining = delay
        // One visible retry interval spans all its countdown steps.
        retryNow?.setWaiting(true)
        defer { retryNow?.setWaiting(false) }
        status(notice)
        while remaining > 0 {
            let step = min(remaining, RequestRetryPolicy.countdownTickSeconds)
            let requested = try await RequestRetryPolicy.sleep(step, retryNow: retryNow, sleep: sleep)
            try Task.checkCancellation()
            if currentTargets != nil, await activeTargets().count > 1 { return true }
            if requested { return false }
            remaining = min(remaining - step, delay - now().timeIntervalSince(start))
            if remaining > 0 { status(notice.countdown(remaining: remaining)) }
        }
        return false
    }
}

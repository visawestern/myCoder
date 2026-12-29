import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging
/// Политика повторных попыток для сбоев провайдеров.
///
/// Репорт 2026-10-30: «The provider returned an empty response…» — это
/// кратковременный сбой, а не ошибка конфигурации; повторные попытки
/// нужны. Политика общая для ВСЕХ провайдеров (direct OpenAI-совместимый,
/// ACP, OpenCode Serve, Mimo Serve).
///
/// Директива владельца 2026-12-16 (книга улучшений, п. 1.2): лимиты и сбои у
/// моделей временные — ошибка сейчас, а через 5 минут модель работает как ни в
/// чём не бывало. Поэтому повторы бесконечны: их прекращает только «Стоп»
/// (отмена задачи) или выход из программы. Пауза растёт 5 → 10 → 20 → 40 →
/// 80 → 160 → 300 с и дальше держится на 300 с (потолок 5 минут), с
/// джиттером ±10%, чтобы чаты не били в провайдера одновременно. Время
/// сброса, которое заявляет провайдер, — только справка в статусе.
package enum RequestRetryPolicy {

    /// Пауза перед первым повтором.
    package static let baseDelaySeconds: TimeInterval = 5
    /// Верхний предел паузы между попытками (5 минут).
    package static let maxDelaySeconds: TimeInterval = 5 * 60
    /// Доля джиттера: ±10%.
    package static let jitterFraction = 0.1

    /// Пауза по умолчанию: настоящий сон, отмена пробрасывается.
    package static let defaultSleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
    /// Источник джиттера по умолчанию: случайное число в −1…1.
    package static let defaultJitter: @Sendable () -> Double = { Double.random(in: -1...1) }

    /// - Input: ошибка. - Output: true — запрос стоит повторить.
    /// - What: временная ошибка повторяется; «Стоп» или изменение привязанной
    ///   конфигурации завершает попытки. Неверный запрос перед
    ///   повтором исправляет вызывающий (см. `ModelRotationLogic.isOversizedRequest`).
    /// - Dependencies: нет.
    package static func isRetryable(_ error: Error) -> Bool {
        !(error is CancellationError || error is DirectRouteInvalidated
            || error is DirectStreamContinuationRefused || error is DirectStreamPartialReplyInterrupted
            || error is OrdinaryCompactionInterrupted || error is OrdinaryUnsupportedWireRoute)
    }

    /// - Input: число уже выполненных попыток, ошибка, потолок (nil — без потолка).
    /// - Output: true — повтор нужен.
    /// - What: потолок задают только тесты; в работе его нет.
    /// - Dependencies: `isRetryable`.
    package static func shouldRetry(_ error: Error, attempt: Int, maxAttempts: Int? = nil) -> Bool {
        guard isRetryable(error) else { return false }
        guard let maxAttempts else { return true }
        return attempt + 1 < maxAttempts
    }

    /// - Input: номер повтора (1 — первый). - Output: пауза в секундах.
    /// - What: 5 · 2^(n−1), не больше 300 с. - Dependencies: нет.
    package static func delayBeforeRetry(attempt: Int) -> TimeInterval {
        let exponent = Double(min(max(0, attempt - 1), 16))
        return min(baseDelaySeconds * pow(2.0, exponent), maxDelaySeconds)
    }

    /// - Input: пауза, случайное число в −1…1.
    /// - Output: пауза ±10%, но не больше потолка 300 с.
    /// - What: разводит повторы разных чатов во времени. - Dependencies: нет.
    package static func jittered(_ delay: TimeInterval, unit: Double) -> TimeInterval {
        let clamped = min(max(unit, -1), 1)
        return min(max(0, delay * (1 + jitterFraction * clamped)), maxDelaySeconds)
    }

    /// Шаг обратного отсчёта: статус паузы обновляется каждые 5 с.
    package static let countdownTickSeconds: TimeInterval = 5
    /// Шаг проверки кнопки «Повторить сейчас» и отмены во время паузы.
    package static let retryNowPollSeconds: TimeInterval = 0.5

    /// Пауза, которую можно прервать кнопкой «Повторить сейчас» (п. 1.2).
    ///
    /// - Input: длительность, сигнал, часы и обработчик остатка паузы.
    ///   Часы вызываются только внутри этой задачи, поэтому `@Sendable` им не нужен
    ///   (так веб-путь ждёт через свой мост, а тесты — через виртуальные часы).
    /// - Output: true только при ручном запросе повтора.
    /// - What: проверяет кнопку каждые 0,5 с и обновляет статус каждые 5 с.
    ///   Без подписчиков сохраняет один вызов часов на всю паузу.
    /// - Dependencies: RetryNowSignal, Task.checkCancellation.
    @discardableResult
    package static func sleep(_ delay: TimeInterval,
                              retryNow: RetryNowSignal?,
                              sleep: (TimeInterval) async throws -> Void = defaultSleep,
                              elapsedClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                              onCountdown: ((TimeInterval) async -> Void)? = nil) async throws -> Bool {
        let duration = min(maxDelaySeconds, max(0, delay))
        retryNow?.setWaiting(true)
        defer { retryNow?.setWaiting(false) }
        let start = elapsedClock()
        var elapsed: TimeInterval = 0
        while elapsed < duration {
            let tick = onCountdown == nil ? duration : min(duration, elapsed + countdownTickSeconds)
            while elapsed < tick {
                try Task.checkCancellation()
                if retryNow?.consume() == true { return true }
                let step = retryNow == nil ? tick - elapsed : min(retryNowPollSeconds, tick - elapsed)
                try await sleep(step)
                // При позднем пробуждении не суммируем задержки каждого опроса.
                // Виртуальный sleep может завершиться без хода системных часов.
                elapsed = max(elapsed + step, elapsedClock() - start)
            }
            try Task.checkCancellation()
            if elapsed < duration {
                await onCountdown?(duration - elapsed)
                elapsed = max(elapsed, elapsedClock() - start)
            }
        }
        return retryNow?.consume() ?? false
    }

    /// - Input: уведомление, сигнал ручного повтора, часы, получатель статуса.
    /// - Output: завершение ожидания или отмена.
    /// - What: передаёт первую строку и последующий обратный отсчёт.
    /// - Dependencies: sleep, RetryNotice.
    package static func wait(_ notice: RetryNotice, retryNow: RetryNowSignal?,
                             sleep: (TimeInterval) async throws -> Void = defaultSleep,
                             onStatus: ((RetryNotice) async -> Void)?) async throws {
        let update: ((TimeInterval) async -> Void)? = onStatus.map { publish in
            { remaining in await publish(notice.countdown(remaining: remaining)) }
        }
        try Task.checkCancellation()
        await onStatus?(notice)
        try await self.sleep(notice.delaySeconds, retryNow: retryNow, sleep: sleep, onCountdown: update)
    }

    /// Выполняет `operation` с повторами, пока ход не отменён и маршрут действителен.
    ///
    /// - Input: потолок попыток (nil — без потолка, так в работе), пауза и
    ///   джиттер (подменяются в тестах), колбэк перед каждой паузой, операция.
    /// - Output: первый успешный результат.
    /// - What: бесконечные повторы с растущей паузой до 5 минут; `onRetry`
    ///   (owner 2026-12-15) вызывается перед каждой паузой — повтор виден в
    ///   статусе и консоли, а не идёт молча.
    /// - Dependencies: `shouldRetry`, `delayBeforeRetry`, `jittered`, `RetryNotice`.
    package static func withRetries<T>(attempts: Int? = nil,
                               retryNow: RetryNowSignal? = nil,
                               sleep: @Sendable (TimeInterval) async throws -> Void = defaultSleep,
                               jitter: @Sendable () -> Double = defaultJitter,
                               onRetry: ((RetryNotice) async -> Void)? = nil,
                               onStatus: ((RetryNotice) async -> Void)? = nil,
                               operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            // F-LLM-12: отмена вызывающего обязана прерывать цикл.
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch {
                guard shouldRetry(error, attempt: attempt, maxAttempts: attempts) else { throw error }
                attempt += 1
                let delay = jittered(delayBeforeRetry(attempt: attempt), unit: jitter())
                let notice = RetryNotice(nextAttempt: attempt + 1, maxAttempts: attempts,
                                         delaySeconds: delay, error: error)
                await onRetry?(notice)
                try await wait(notice, retryNow: retryNow, sleep: sleep, onStatus: onStatus)
            }
        }
    }
}

/// Один предстоящий повтор: какая попытка, из скольких, через сколько и почему.
package struct RetryNotice {
    /// Номер следующей попытки (1-based, первая попытка — 1).
    package let nextAttempt: Int
    /// Потолок попыток; nil — повторы без потолка (так в работе).
    package let maxAttempts: Int?
    package private(set) var delaySeconds: TimeInterval
    package private(set) var isCountdown = false
    package let error: Error
    /// Когда, по словам провайдера, сбросится лимит (только справка).
    package let claimedReset: Date?
    /// Момент, от которого считается заявленный сброс.
    package private(set) var now: Date

    /// - Input: сколько секунд осталось до следующей попытки.
    /// - Output: обновлённая строка без изменения заявленного момента сброса.
    /// - What: изменяет только время отображения, сохраняя номер запроса.
    /// - Dependencies: Date.
    package func countdown(remaining: TimeInterval) -> RetryNotice {
        var copy = self
        copy.delaySeconds = remaining
        copy.now = now.addingTimeInterval(delaySeconds - remaining)
        copy.isCountdown = true
        return copy
    }

    package init(nextAttempt: Int, maxAttempts: Int?, delaySeconds: TimeInterval, error: Error,
                 now: Date = Date()) {
        self.nextAttempt = nextAttempt
        self.maxAttempts = maxAttempts
        self.delaySeconds = delaySeconds
        self.error = error
        self.now = now
        if case .limit(let resetAt) = ModelRotationLogic.classify(error, now: now) {
            claimedReset = resetAt
        } else {
            claimedReset = nil
        }
    }

    /// - Input: none.
    /// - Output: «ошибка — попытка N, следующая через S с» и, если провайдер
    ///   назвал время сброса, «провайдер: сброс через T (не используется)».
    /// - What: текст для статуса рядом с «Генерация...» и для консоли.
    /// - Dependencies: `ChatConsoleLog.shortError`, `ModelRotationLogic.humanDuration`, `L.t`.
    package var text: String {
        let seconds = delaySeconds < 10 ? String(format: "%.1f", delaySeconds) : String(Int(delaySeconds))
        let short = ChatConsoleLog.shortError(error)
        var line: String
        if let maxAttempts {
            line = L.t("Request failed: %@ — retry %@ of %@ in %@ s",
                       short, String(nextAttempt), String(maxAttempts), seconds)
        } else {
            line = L.t("Request failed: %@ — attempt %@ in %@ s, retries until Stop", short, String(nextAttempt), seconds)
        }
        if let claimedReset, claimedReset > now {
            line += " · " + L.t("provider says reset in %@ (not used, checking every 5 min)",
                                ModelRotationLogic.humanDuration(claimedReset.timeIntervalSince(now)))
        }
        return line
    }
}

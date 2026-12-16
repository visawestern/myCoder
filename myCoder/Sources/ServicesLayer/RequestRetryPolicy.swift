import Foundation

import MyCoderCore
import MyCoderStorage
/// Политика повторных попыток для ТРАНЗИЕНТНЫХ сбоев провайдеров.
///
/// Репорт 2026-10-30: «The provider returned an empty response…» — это
/// кратковременный сбой, а не ошибка конфигурации; повторные попытки
/// нужны. Политика общая для ВСЕХ провайдеров (direct OpenAI-совместимый,
/// ACP, OpenCode Serve, Mimo Serve) и покрывает:
/// - пустые ответы (emptyResponse) всех провайдеров;
/// - HTTP-статусы, которые подразумевают повтор: 408, 429, 500, 502,
///   503, 504.
///
/// Лимит: до 10 суммарных попыток; пауза растёт экспоненциально
/// (0.5с → 1с → 2с …) и обрезается на 60 секундах. Ошибки вне этого
/// класса (401/403/404, транспорт, parse) НЕ ретраятся — повтор их скроет.
package enum RequestRetryPolicy {

    /// Суммарное число попыток (включая первую).
    package static let defaultMaxAttempts = 10
    /// Верхний предел паузы между попытками.
    package static let maxDelaySeconds: TimeInterval = 60
    /// HTTP-статусы, которые подразумевают повтор.
    package static let retryableStatuses: Set<Int> = [408, 429, 500, 502, 503, 504]

    /// Является ли ошибка транзиентной (стоит ли её повторять).
    package static func isRetryable(_ error: Error) -> Bool {
        if case DirectChatError.emptyResponse = error { return true }
        if case DirectChatError.http(let status, _) = error, retryableStatuses.contains(status) { return true }
        if case OpenCodeServeError.emptyResponse = error { return true }
        if case OpenCodeServeError.http(let status, _) = error, retryableStatuses.contains(status) { return true }
        if case ACPError.emptyResponse = error { return true }
        if case ACPError.httpError(let status, _) = error, retryableStatuses.contains(status) { return true }
        if case MimoServeError.emptyResponse = error { return true }
        if case MimoServeError.httpError(let status, _) = error, retryableStatuses.contains(status) { return true }
        return false
    }

    /// `attempt` — число УЖЕ выполненных попыток (0..). Повтор возможен,
    /// пока суммарно не исчерпаны `maxAttempts`.
    package static func shouldRetry(_ error: Error,
                            attempt: Int,
                            maxAttempts: Int = defaultMaxAttempts) -> Bool {
        attempt + 1 < maxAttempts && isRetryable(error)
    }

    /// Экспоненциальная пауза, ограниченная 60 секундами.
    package static func delayBeforeRetry(attempt: Int) -> TimeInterval {
        min(0.5 * pow(2.0, Double(max(0, attempt))), maxDelaySeconds)
    }

    /// Выполняет `operation`, ретрая только транзиентные сбои.
    /// `attempts` — суммарное число попыток (включая первую).
    /// `onRetry` (owner 2026-12-15) вызывается перед каждой паузой: повторы
    /// раньше шли молча до ~5 минут, а чат показывал только «Генерация...».
    package static func withRetries<T>(attempts: Int = defaultMaxAttempts,
                               onRetry: ((RetryNotice) async -> Void)? = nil,
                               operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while attempt < attempts {
            // F-LLM-12: отмена вызывающего обязана прерывать цикл — пауза
            // ниже бросает CancellationError, а здесь страхуемся на случай
            // отмены между попытками.
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await operation()
            } catch {
                guard shouldRetry(error, attempt: attempt, maxAttempts: attempts) else {
                    throw error
                }
                attempt += 1
                let delay = delayBeforeRetry(attempt: attempt)
                await onRetry?(RetryNotice(nextAttempt: attempt + 1, maxAttempts: attempts,
                                           delaySeconds: delay, error: error))
                // try (не try?): отмена во время паузы пробрасывается наружу,
                // а не глотается с последующим лишним запросом к провайдеру.
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        // Недостижимо: цикл выходит только через return или итоговый throw.
        throw DirectChatError.transport("retries exhausted")
    }
}

/// Один предстоящий повтор: какая попытка, из скольких, через сколько и почему.
package struct RetryNotice {
    /// Номер следующей попытки (1-based, первая попытка — 1).
    package let nextAttempt: Int
    package let maxAttempts: Int
    package let delaySeconds: TimeInterval
    package let error: Error

    package init(nextAttempt: Int, maxAttempts: Int, delaySeconds: TimeInterval, error: Error) {
        self.nextAttempt = nextAttempt
        self.maxAttempts = maxAttempts
        self.delaySeconds = delaySeconds
        self.error = error
    }

    /// - Input: none. - Output: строка «ошибка — повтор N из M через S с».
    /// - What: текст для статуса рядом с «Генерация...» и для консоли.
    /// - Dependencies: `ChatConsoleLog.shortError`, `L.t`.
    package var text: String {
        let seconds = delaySeconds < 10 ? String(format: "%.1f", delaySeconds) : String(Int(delaySeconds))
        return L.t("Request failed: %@ — retry %@ of %@ in %@ s",
                   ChatConsoleLog.shortError(error), String(nextAttempt), String(maxAttempts), seconds)
    }
}

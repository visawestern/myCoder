import Foundation

import MyCoderCore
import MyCoderStorage

/// Причина повтора в веб-пути: что именно вендор сделал не так.
///
/// Это `Error`, чтобы веб-путь строил тот же `RetryNotice`, что и прямые
/// провайдеры (книга, п. 1.2): одна строка статуса, один обратный отсчёт,
/// одна консоль.
package enum WebVendorRetryReason: LocalizedError, Equatable {
    /// Kimi показал окно «слишком много людей»; окно закрыто.
    case overloaded
    /// Квота Kimi всё ещё исчерпана после переключения модели.
    case quotaExhausted
    /// Вендор отрисовал заглушку вместо ответа.
    case emptyResponse

    /// - Input: нет.
    /// - Output: короткая причина для строки повтора.
    /// - What: локализованный текст, который `ChatConsoleLog.shortError` берёт в статус.
    /// - Dependencies: `L.t`.
    package var errorDescription: String? {
        switch self {
        case .overloaded: return L.t("Kimi is overloaded (busy notice dismissed)")
        case .quotaExhausted: return L.t("Kimi quota is still exhausted")
        case .emptyResponse: return L.t("The provider failed to generate a response")
        }
    }

    /// Метка для `AppLog`: стабильная, не зависит от языка интерфейса.
    package var logTag: String {
        switch self {
        case .overloaded: return "kimiOverloaded"
        case .quotaExhausted: return "kimiQuotaExhausted"
        case .emptyResponse: return "emptyResponse"
        }
    }
}

/// Управление паузами повторов веб-пути: те же часы, кнопка «Повторить сейчас»
/// и получатель статуса, что у прямых провайдеров (книга, п. 1.2).
package struct WebRetryControls {
    /// Кнопка «Повторить сейчас»; nil — пауза идёт до конца.
    package var retryNow: RetryNowSignal?
    /// Часы паузы; nil — `bridge.wait` (в тестах мост ждёт мгновенно).
    package var sleep: ((TimeInterval) async throws -> Void)?
    /// Источник джиттера в −1…1.
    package var jitter: () -> Double = RequestRetryPolicy.defaultJitter
    /// Строка повтора и обратный отсчёт каждые 5 с.
    package var onStatus: ((RetryNotice) async -> Void)?
    /// Пауза кончилась, запрос повторяется: строку повтора пора убрать.
    package var onResume: (() async -> Void)?

    package init(retryNow: RetryNowSignal? = nil,
                 sleep: ((TimeInterval) async throws -> Void)? = nil,
                 jitter: @escaping () -> Double = RequestRetryPolicy.defaultJitter,
                 onStatus: ((RetryNotice) async -> Void)? = nil,
                 onResume: (() async -> Void)? = nil) {
        self.retryNow = retryNow
        self.sleep = sleep
        self.jitter = jitter
        self.onStatus = onStatus
        self.onResume = onResume
    }
}

/// Повторы в веб-пути (книга, п. 1.2): перегрузка, квота и пустой ответ вендора
/// не завершают ход. Пауза растёт до 5 минут, статус обновляется каждые 5 с,
/// ожидание прекращает только «Стоп» (отмена задачи) — сразу, без досыпания.
extension WebChatDriver {

    /// - Input: причина повтора и номер ожидания (1-based).
    /// - Output: назначенная пауза в секундах.
    /// - What: строит `RetryNotice` и ждёт через `RequestRetryPolicy.wait`:
    ///   статус сразу и каждые 5 с, кнопка «Повторить сейчас» прерывает паузу,
    ///   отмена пробрасывается немедленно. После паузы зовёт `onResume`.
    /// - Dependencies: `RequestRetryPolicy`, `RetryNotice`, `bridge.wait`, `AppLog`.
    @discardableResult
    package func waitBeforeVendorRetry(_ reason: WebVendorRetryReason, attempt: Int) async throws -> TimeInterval {
        let delay = RequestRetryPolicy.jittered(RequestRetryPolicy.delayBeforeRetry(attempt: attempt),
                                                unit: retry.jitter())
        let notice = RetryNotice(nextAttempt: attempt + 1, maxAttempts: nil, delaySeconds: delay, error: reason)
        AppLog.append("⏳ [WebChatDriver] \(reason.logTag): attempt \(attempt + 1) in \(Int(delay.rounded()))s")
        try await RequestRetryPolicy.wait(notice, retryNow: retry.retryNow, sleep: { seconds in
            if let customSleep = retry.sleep {
                try await customSleep(seconds)
            } else {
                // `wait(ms:)` молча выходит при отмене; отмену проверяет сама пауза.
                await bridge.wait(ms: Int((seconds * 1000).rounded()))
            }
        }, onStatus: retry.onStatus)
        await retry.onResume?()
        return delay
    }

    /// - Input: номер ожидания.
    /// - Output: назначенная пауза.
    /// - What: закрывает модалку перегрузки и ждёт повтора той же сессии.
    /// - Dependencies: `dismissOverloadModal`, `waitBeforeVendorRetry`.
    @discardableResult
    package func waitForOverloadRetry(attempt: Int) async throws -> TimeInterval {
        await dismissOverloadModal()
        return try await waitBeforeVendorRetry(.overloaded, attempt: attempt)
    }

    /// - Input: номер ожидания.
    /// - Output: назначенная пауза.
    /// - What: ждёт перед повторной проверкой квоты.
    /// - Dependencies: `waitBeforeVendorRetry`.
    @discardableResult
    package func waitForQuotaRetry(attempt: Int) async throws -> TimeInterval {
        try await waitBeforeVendorRetry(.quotaExhausted, attempt: attempt)
    }

    /// - Input: подписчик событий и стабильность лимита.
    /// - Output: true — ход можно продолжать; false — прерывание требует выхода.
    /// - What: ждёт капчу, перегрузку и квоту Kimi, проверяя отмену на каждом
    ///   шаге; прочие прерывания отдаёт наружу.
    /// - Dependencies: `checkInterruptions`, `waitForCaptchaResolution`,
    ///   `waitForOverloadRetry`, `waitForQuotaRetry`.
    package func waitForStartInterruptions(emit: (WebChatEvent) -> Void,
                                          limitStability: LimitStabilityBox) async throws -> Bool {
        var waits = 0
        while true {
            try Task.checkCancellation()
            guard let interruption = try await checkInterruptions(
                emit: emit, limitStability: limitStability) else { return true }
            if case .captchaDetected = interruption {
                emit(interruption)
                try await waitForCaptchaResolution(emit: emit)
            } else if case .kimiOverloaded = interruption {
                waits += 1
                try await waitForOverloadRetry(attempt: waits)
                limitStability.consecutive = 0
            } else if case .kimiQuotaExhausted = interruption {
                waits += 1
                try await waitForQuotaRetry(attempt: waits)
                limitStability.consecutive = 0
            } else {
                emit(interruption)
                StreamDiagnostics.log("🔄 [WebChatDriver] runTurn interrupted", channel: .agent)
                return false
            }
        }
    }
}

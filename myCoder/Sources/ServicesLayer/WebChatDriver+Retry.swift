import Foundation

import MyCoderCore
import MyCoderStorage

/// Повторы в веб-пути (книга, п. 1.2): перегрузка, квота и пустой ответ вендора
/// не завершают ход. Пауза растёт до 5 минут, ожидание прекращает только
/// «Стоп» (отмена задачи).
extension WebChatDriver {

    /// - Input: номер ожидания (1-based).
    /// - Output: пауза с джиттером.
    /// - What: 5 · 2^(n−1), не больше 300 с, ±10% — как в общих повторах.
    /// - Dependencies: `RequestRetryPolicy`.
    private func vendorRetryPause(attempt: Int) -> TimeInterval {
        RequestRetryPolicy.jittered(RequestRetryPolicy.delayBeforeRetry(attempt: attempt),
                                    unit: Double.random(in: -1...1))
    }

    /// - Input: подписчик событий и номер ожидания.
    /// - Output: выжданная пауза.
    /// - What: закрывает модалку перегрузки, ждёт паузу, пишет статус и лог.
    /// - Dependencies: `dismissOverloadModal`, `bridge.wait`.
    @discardableResult
    package func waitForOverloadRetry(emit: (WebChatEvent) -> Void, attempt: Int) async -> TimeInterval {
        let pause = vendorRetryPause(attempt: attempt)
        emit(.streaming("Kimi is overloaded — dismissed the notice, waiting \(Int(pause.rounded()))s before retrying…"))
        await dismissOverloadModal()
        await bridge.wait(ms: Int(pause * 1000))
        AppLog.append("⏳ [WebChatDriver] kimiOverloaded: waited \(Int(pause))s, retrying")
        return pause
    }

    /// - Input: подписчик событий и номер ожидания.
    /// - Output: выжданная пауза.
    /// - What: сообщает о повторной проверке квоты и ждёт паузу.
    /// - Dependencies: `vendorRetryPause`, `bridge.wait`.
    @discardableResult
    package func waitForQuotaRetry(emit: (WebChatEvent) -> Void, attempt: Int) async -> TimeInterval {
        let pause = vendorRetryPause(attempt: attempt)
        emit(.streaming("Kimi quota is still exhausted — checking again in \(Int(pause.rounded()))s…"))
        await bridge.wait(ms: Int(pause * 1000))
        return pause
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
                await waitForOverloadRetry(emit: emit, attempt: waits)
                limitStability.consecutive = 0
            } else if case .kimiQuotaExhausted = interruption {
                waits += 1
                await waitForQuotaRetry(emit: emit, attempt: waits)
                limitStability.consecutive = 0
            } else {
                emit(interruption)
                StreamDiagnostics.log("🔄 [WebChatDriver] runTurn interrupted", channel: .agent)
                return false
            }
        }
    }
}

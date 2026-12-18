import SwiftUI

extension ChatPanelView {
    /// - Input: ошибка, оставшееся время, исходный чат запроса.
    /// - Output: статус и строка в журнале этого чата.
    /// - What: не записывает обратный отсчёт в текст ответа модели.
    /// - Dependencies: GenerationLogStore, RetryNotice.
    @MainActor
    package func publishProviderRetry(_ notice: RetryNotice, sessionID: String?) {
        guard let sessionID, !Task.isCancelled else { return }
        let message = notice.text
        // В постоянный лог — только строку повтора, не каждые 5 с отсчёта.
        if !notice.isCountdown {
            GenerationLogStore.shared.log(sessionID: sessionID, message)
        }
        GenerationLogStore.shared.setStatus(sessionID: sessionID, message)
    }

    /// - Input: сессия, чей статус повтора нужно снять.
    /// - Output: нет.
    /// - What: убирает строку повтора после успешного ответа, чтобы баннер и
    ///   консоль не показывали просроченный статус.
    /// - Dependencies: GenerationLogStore.
    @MainActor
    package func clearProviderRetry(sessionID: String?) {
        guard let sessionID else { return }
        GenerationLogStore.shared.setStatus(sessionID: sessionID, nil)
    }

    /// - Input: чат веб-хода.
    /// - Output: управление паузами повторов веб-пути.
    /// - What: веб-путь получает ту же кнопку «Повторить сейчас», ту же строку
    ///   повтора с обратным отсчётом и ту же уборку статуса, что и прямые
    ///   провайдеры (книга, п. 1.2).
    /// - Dependencies: RetryNowSignal, publishProviderRetry, clearProviderRetry.
    @MainActor
    package func webRetryControls(sessionID: String) -> WebRetryControls {
        WebRetryControls(
            retryNow: retryNowSignal,
            onStatus: { notice in self.publishProviderRetry(notice, sessionID: sessionID) },
            onResume: { self.clearProviderRetry(sessionID: sessionID) })
    }
}

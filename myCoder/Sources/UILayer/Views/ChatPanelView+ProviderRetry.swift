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
            appState.environment.console.store.log(sessionID: sessionID, message)
        }
        appState.environment.console.store.setStatus(sessionID: sessionID, message)
    }

    /// - Input: сессия, чей статус повтора нужно снять.
    /// - Output: нет.
    /// - What: убирает строку повтора после успешного ответа, чтобы баннер и
    ///   консоль не показывали просроченный статус.
    /// - Dependencies: GenerationLogStore.
    @MainActor
    package func clearProviderRetry(sessionID: String?) {
        guard let sessionID else { return }
        appState.environment.console.store.setStatus(sessionID: sessionID, nil)
    }

}

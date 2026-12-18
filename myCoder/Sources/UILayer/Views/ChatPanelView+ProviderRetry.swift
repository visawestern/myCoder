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
        GenerationLogStore.shared.log(sessionID: sessionID, message)
        GenerationLogStore.shared.setStatus(sessionID: sessionID, message)
    }
}

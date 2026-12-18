import Foundation

import MyCoderCore
import MyCoderStorage
package enum SessionBusyRetryLogic {
    package static let maxRetries = 3

    package struct RetryPlan: Equatable {
        package let retryCount: Int
        package let sessionID: String
        package let assistantMessageID: String
        package let messageID: String

        package init(retryCount: Int, sessionID: String, assistantMessageID: String, messageID: String) {
            self.retryCount = retryCount
            self.sessionID = sessionID
            self.assistantMessageID = assistantMessageID
            self.messageID = messageID
        }
    }

    /// - Input: `retryCount`.
    /// - Output: true, пока попыток меньше `maxRetries`.
    /// - What: ограничивает повторы при занятой сессии.
    /// - Dependencies: `maxRetries`.
    package static func shouldRetry(retryCount: Int) -> Bool {
        retryCount >= 0 && retryCount < maxRetries
    }

    /// - Input: текущий план и флаг отмены.
    /// - Output: план со следующей попыткой или nil.
    /// - What: инкрементит retryCount, сохраняя id сессии и сообщения.
    /// - Dependencies: `RetryPlan`, `shouldRetry`.
    package static func nextPlan(from current: RetryPlan, isCancelled: Bool = false) -> RetryPlan? {
        guard !isCancelled, shouldRetry(retryCount: current.retryCount) else { return nil }
        return RetryPlan(
            retryCount: current.retryCount + 1,
            sessionID: current.sessionID,
            assistantMessageID: current.assistantMessageID,
            messageID: current.messageID
        )
    }
}

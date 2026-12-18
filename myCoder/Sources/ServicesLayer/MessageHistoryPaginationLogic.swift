import Foundation

import MyCoderCore
import MyCoderStorage
package enum MessageHistoryPaginationLogic {
    package static let initialLimit = 20

    /// - Input: `currentLimit` — текущий лимит.
    /// - Output: следующий лимит с шагом `initialLimit`.
    /// - What: не даёт лимиту опуститься ниже стартового.
    /// - Dependencies: `initialLimit`.
    package static func nextLimit(after currentLimit: Int) -> Int {
        max(initialLimit, currentLimit) + initialLimit
    }

    /// - Input: полученное число и запрошенный лимит.
    /// - Output: true, если получено не меньше запрошенного.
    /// - What: признак, что страница полная и может быть ещё.
    /// - Dependencies: нет.
    package static func hasMore(receivedCount: Int, requestedLimit: Int) -> Bool {
        receivedCount >= requestedLimit
    }
}

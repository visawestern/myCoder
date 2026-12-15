import Foundation

import MyCoderCore
import MyCoderStorage
package enum MessageHistoryPaginationLogic {
    package static let initialLimit = 20

    package static func nextLimit(after currentLimit: Int) -> Int {
        max(initialLimit, currentLimit) + initialLimit
    }

    package static func hasMore(receivedCount: Int, requestedLimit: Int) -> Bool {
        receivedCount >= requestedLimit
    }
}

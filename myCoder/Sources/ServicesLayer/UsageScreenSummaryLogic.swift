import Foundation

import MyCoderCore
import MyCoderStorage
package enum UsageScreenSummaryLogic {
    /// Counts usage-bearing assistant records in the already-filtered period.
    /// This deliberately does not use raw all-time database message counts,
    /// because the Usage screen's other cards are scoped to the selected range.
    /// - Input: `points` — уже отфильтрованные точки за период.
    /// - Output: число записей с расходом за период.
    /// - What: считает точки периода, а не все сообщения за всё время.
    /// - Dependencies: `UsageDataPoint`.
    package static func messageCount(for points: [UsageDataPoint]) -> Int {
        points.count
    }
}

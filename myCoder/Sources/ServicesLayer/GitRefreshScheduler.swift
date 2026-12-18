import Foundation

import MyCoderCore
import MyCoderStorage
package enum GitRefreshScheduler {
    /// - Input: `explicit` — id из запроса; `selected` — id выбранной сессии.
    /// - Output: первый непустой id или nil.
    /// - What: приоритет у явного id, затем у выбранной сессии.
    /// - Dependencies: нет.
    package static func resolvedSessionID(explicit: String?, selected: String?) -> String? {
        if let explicit, !explicit.isEmpty { return explicit }
        if let selected, !selected.isEmpty { return selected }
        return nil
    }
}

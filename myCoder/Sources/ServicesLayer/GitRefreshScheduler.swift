import Foundation

import MyCoderCore
import MyCoderStorage
package enum GitRefreshScheduler {
    package static func resolvedSessionID(explicit: String?, selected: String?) -> String? {
        if let explicit, !explicit.isEmpty { return explicit }
        if let selected, !selected.isEmpty { return selected }
        return nil
    }
}

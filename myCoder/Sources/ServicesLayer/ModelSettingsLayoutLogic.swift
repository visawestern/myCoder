import Foundation

import MyCoderCore
import MyCoderStorage
package enum ModelSettingsLayoutMode: Equatable {
    case compact
    case wide
}

package enum ModelSettingsLayoutLogic {
    package static let wideMinimumWidth: CGFloat = 760

    /// - Input: `availableWidth` — доступная ширина панели.
    /// - Output: `.wide`, если ширина не меньше `wideMinimumWidth`, иначе `.compact`.
    /// - What: выбирает раскладку настроек модели по ширине.
    /// - Dependencies: `wideMinimumWidth`, `ModelSettingsLayoutMode`.
    package static func mode(availableWidth: CGFloat) -> ModelSettingsLayoutMode {
        availableWidth >= wideMinimumWidth ? .wide : .compact
    }
}

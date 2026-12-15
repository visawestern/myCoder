import Foundation

import MyCoderCore
import MyCoderStorage
package enum ModelSettingsLayoutMode: Equatable {
    case compact
    case wide
}

package enum ModelSettingsLayoutLogic {
    package static let wideMinimumWidth: CGFloat = 760

    package static func mode(availableWidth: CGFloat) -> ModelSettingsLayoutMode {
        availableWidth >= wideMinimumWidth ? .wide : .compact
    }
}

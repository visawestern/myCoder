import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebDetectionStatusLogic {
    package static func statusText(modelCount: Int) -> String {
        modelCount > 0
            ? "myCoder detected \(modelCount) models"
            : "myCoder will detect models after login"
    }
}

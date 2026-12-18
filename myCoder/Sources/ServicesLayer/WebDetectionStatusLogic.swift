import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebDetectionStatusLogic {
    /// - Input: `modelCount` — сколько моделей найдено.
    /// - Output: текст статуса для UI.
    /// - What: при найденных моделях сообщает их число, иначе просит залогиниться.
    /// - Dependencies: нет.
    package static func statusText(modelCount: Int) -> String {
        modelCount > 0
            ? "myCoder detected \(modelCount) models"
            : "myCoder will detect models after login"
    }
}

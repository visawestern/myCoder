import Foundation

import MyCoderCore
import MyCoderStorage
package enum WorkspaceSelectionLogic {
    /// - Input: прежний и новый id.
    /// - Output: true, если новый id непустой и отличается от прежнего.
    /// - What: не перезагружает сессии при повторном выборе.
    /// - Dependencies: нет.
    package static func shouldReloadSessions(previousID: String?, newID: String?) -> Bool {
        guard let newID, !newID.isEmpty else { return false }
        return previousID != newID
    }

    /// - Input: выбранный и загруженный id.
    /// - Output: true, если загруженные сессии относятся к выбранному.
    /// - What: отбрасывает устаревшие результаты загрузки.
    /// - Dependencies: нет.
    package static func shouldApplyLoadedSessions(selectedID: String?, loadedID: String) -> Bool {
        guard let selectedID, !selectedID.isEmpty, !loadedID.isEmpty else { return false }
        return selectedID == loadedID
    }
}

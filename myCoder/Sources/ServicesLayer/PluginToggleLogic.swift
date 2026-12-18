import Foundation

import MyCoderCore
import MyCoderStorage
package enum PluginToggleLogic {
    /// - Input: `disabledIDs`; `pluginID`.
    /// - Output: список без pluginID, если он был, иначе с ним.
    /// - What: переключает плагин в списке отключённых.
    /// - Dependencies: нет.
    package static func toggledDisabledIDs(_ disabledIDs: [String], pluginID: String) -> [String] {
        var result = disabledIDs
        if let index = result.firstIndex(of: pluginID) {
            result.remove(at: index)
        } else {
            result.append(pluginID)
        }
        return result
    }

    /// - Input: `pluginID`; `disabledIDs`.
    /// - Output: true, если плагина нет среди отключённых.
    /// - What: проверка включённости плагина.
    /// - Dependencies: нет.
    package static func isEnabled(pluginID: String, disabledIDs: [String]) -> Bool {
        !disabledIDs.contains(pluginID)
    }
}

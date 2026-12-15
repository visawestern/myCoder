import Foundation

import MyCoderCore
import MyCoderStorage
package enum PluginToggleLogic {
    package static func toggledDisabledIDs(_ disabledIDs: [String], pluginID: String) -> [String] {
        var result = disabledIDs
        if let index = result.firstIndex(of: pluginID) {
            result.remove(at: index)
        } else {
            result.append(pluginID)
        }
        return result
    }

    package static func isEnabled(pluginID: String, disabledIDs: [String]) -> Bool {
        !disabledIDs.contains(pluginID)
    }
}

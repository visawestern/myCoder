import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectHeaderContextLogic {
    package static func shouldShowBranch(selectedWorkspace: Bool, selectedLegacyProject: Bool) -> Bool {
        selectedWorkspace || selectedLegacyProject
    }
}

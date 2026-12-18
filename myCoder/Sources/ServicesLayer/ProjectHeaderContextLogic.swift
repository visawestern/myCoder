import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectHeaderContextLogic {
    /// - Input: `selectedWorkspace` — выбран workspace; `selectedLegacyProject` — выбран legacy-проект.
    /// - Output: true, если у выбранного элемента есть git-контекст для строки ветки.
    /// - What: показывает строку ветки при любом из двух видов выбора.
    /// - Dependencies: нет.
    package static func shouldShowBranch(selectedWorkspace: Bool, selectedLegacyProject: Bool) -> Bool {
        selectedWorkspace || selectedLegacyProject
    }
}

import Foundation

import MyCoderCore
import MyCoderStorage
/// User directive 2026-09-08: the app must reopen the project the user last
/// worked in at startup, with its sidebar group expanded (the sidebar already
/// expands the selected project's group, so restoring the selection is
/// enough). Pure resolution for testability.
package enum WorkspaceRestoreLogic {
    /// The workspace to reopen: the saved one when it still exists, otherwise
    /// the most recently used existing workspace, otherwise nil (fresh install
    /// / everything deleted — the app starts with no selection, as before).
    /// - Input: `workspaces` — доступные workspace; `savedID` — сохранённый id.
    /// - Output: сохранённый workspace, если он ещё есть, иначе первый, иначе nil.
    /// - What: восстанавливает выбор workspace после запуска.
    /// - Dependencies: `Workspace`.
    package static func restore(workspaces: [Workspace], savedID: String?) -> Workspace? {
        if let savedID, !savedID.isEmpty,
           let saved = workspaces.first(where: { $0.id == savedID }) {
            return saved
        }
        return workspaces.first
    }
}

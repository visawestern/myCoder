import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectSessionRoutingLogic {
    package struct WorkspacePath: Equatable {
        package let id: String
        package let path: String

        package init(id: String, path: String) {
            self.id = id
            self.path = path
        }
    }

    /// - Input: `projectID`; `selectedPath`; `workspaces` — пути проектов.
    /// - Output: путь проекта из workspace по id, иначе сам path-подобный projectID, иначе nil.
    /// - What: находит каталог проекта для сессии.
    /// - Dependencies: `WorkspacePath`.
    package static func path(
        projectID: String,
        selectedPath: String?,
        workspaces: [WorkspacePath]
    ) -> String? {
        if let workspace = workspaces.first(where: { $0.id == projectID }) {
            return workspace.path
        }
        if projectID.hasPrefix("/") {
            return projectID
        }
        return nil
    }
}

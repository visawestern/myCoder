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

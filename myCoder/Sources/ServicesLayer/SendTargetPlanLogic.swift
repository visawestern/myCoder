import Foundation

import MyCoderCore
import MyCoderStorage
/// Decides what a send targets when the caller did not name a chat.
///
/// `/api/send` used to always create a standalone chat, so an open project was
/// ignored: the chat's directory became the home folder, the system prompt said
/// `cwd: /Users/apple`, and the model — handed a context pack full of project
/// files — answered "the project is not in the current directory" and searched
/// the whole disk (live run 2026-11-03). The target follows the open project.
package struct SendTargetPlan: Equatable {
    package let createsStandalone: Bool
    package let workspacePath: String
    package let workingDirectory: String
    package let reusesChatId: String?

    package init(createsStandalone: Bool, workspacePath: String, workingDirectory: String, reusesChatId: String? = nil) {
        self.createsStandalone = createsStandalone
        self.workspacePath = workspacePath
        self.workingDirectory = workingDirectory
        self.reusesChatId = reusesChatId
    }
}

package enum SendTargetPlanLogic {

    /// - Input: `chatId`; `selectedWorkspace`; `homeDirectory` для projectless.
    /// - Output: план отправки: standalone, путь workspace, рабочий каталог, переиспользуемый chatId.
    /// - What: решает, создать ли standalone-чат и где выполнять работу.
    /// - Dependencies: `SendTargetPlan`, `ChatSession.standaloneProjectKey`.
    package static func plan(chatId: String?,
                     selectedWorkspace: Workspace?,
                     homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path) -> SendTargetPlan {
        let existing = (chatId?.isEmpty == false) ? chatId : nil
        let workspacePath = selectedWorkspace?.path ?? ChatSession.standaloneProjectKey
        let isProjectless = selectedWorkspace == nil
            || workspacePath == ChatSession.standaloneProjectKey
        return SendTargetPlan(
            createsStandalone: existing == nil && isProjectless,
            workspacePath: workspacePath,
            workingDirectory: isProjectless ? homeDirectory : workspacePath,
            reusesChatId: existing
        )
    }
}

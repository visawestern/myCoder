import Foundation

import MyCoderCore
import MyCoderStorage
/// Which project's context a turn must collect.
///
/// A chat owns its project (`ChatSession.directory`). The context collection
/// used the globally selected workspace, so a chat opened for project A could
/// collect (and send to the model) files, rules and plans of project B —
/// live check 2026-11-08: a myCoder chat received llama.cpp context. The
/// session's root wins; the workspace is only the fallback for chats that
/// have no project yet (brand-new sessions, standalone chats).
package enum SessionProjectRootLogic {

    /// - Input: каталог сессии и путь выбранного workspace.
    /// - Output: корень проекта; пустая строка для standalone-чата.
    /// - What: приоритет у каталога сессии; standalone не наследует чужой workspace.
    /// - Dependencies: `ChatSession.standaloneProjectKey`.
    package static func resolve(sessionDirectory: String?, selectedWorkspacePath: String?) -> String {
        if let sessionDirectory {
            let trimmed = sessionDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                // A standalone chat is deliberately projectless. Falling back
                // to the globally selected workspace fed another project's
                // files and rules into it (live 2026-11-12: the aquarium chat
                // received myCoder context while writing to the home folder).
                if trimmed == ChatSession.standaloneProjectKey { return "" }
                return trimmed
            }
        }
        return selectedWorkspacePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

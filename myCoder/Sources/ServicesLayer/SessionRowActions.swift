import Foundation

import MyCoderCore
import MyCoderStorage
package enum SessionRowActions {
    /// Папка для «Show in Finder» по каталогу сессии.
    ///
    /// - Input: `directory` — каталог сессии; пустой или
    ///   `standaloneProjectKey` означает «живёт только в БД».
    /// - Output: URL существующего на вид абсолютного пути или nil.
    /// - What: единое правило и для проектного чата, и для чата без проекта.
    /// - Dependencies: `ChatSession.standaloneProjectKey`.
    package static func showInFinderURL(directory: String) -> URL? {
        guard !directory.isEmpty,
              directory != ChatSession.standaloneProjectKey,
              directory.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: directory)
    }

    /// Folder to reveal for a session row, or nil when there is nothing
    /// to show (standalone chats live only in the database).
    /// - Input: `session` — чат строки; `workspace` — проект строки.
    /// - Output: папка для показа в Finder или nil, если показывать нечего.
    /// - What: берёт каталог сессии, для standalone — каталог workspace.
    /// - Dependencies: `showInFinderURL(directory:)`, `ChatSession`, `Workspace`.
    package static func showInFinderURL(session: ChatSession, workspace: Workspace) -> URL? {
        showInFinderURL(directory: session.directory.isEmpty ? workspace.path : session.directory)
    }
}

import Foundation

import MyCoderCore
import MyCoderStorage
package enum WorkspaceListBuilder {

    /// - Input: `sessions`; `projectWorktree` (пока не используется).
    /// - Output: workspace-ы, собранные из каталогов сессий.
    /// - What: оставляет сессии с непустым путём и собирает из них workspace-ы.
    /// - Dependencies: `ChatSession.normalizedPath`, `latestDate`, `Workspace`.
    package static func build(from sessions: [ChatSession], projectWorktree: String?) -> [Workspace] {
        _ = projectWorktree
        let eligible = sessions.filter { session in
            let path = ChatSession.normalizedPath(session.directory)
            guard !path.isEmpty else { return false }
            return true
        }

        let grouped = Dictionary(grouping: eligible) { ChatSession.normalizedPath($0.directory) }

        let workspaces: [Workspace] = grouped.map { path, groupedSessions in
            let sortedSessions = groupedSessions.sorted { $0.updatedAt > $1.updatedAt }
            let name = (path as NSString).lastPathComponent
            return Workspace(
                id: path,
                name: name,
                path: path,
                branch: sortedSessions.first?.branch,
                tasks: sortedSessions.map {
                    WorkspaceTask(id: $0.id, title: $0.title, duration: $0.durationLabel)
                }
            )
        }

        return workspaces.sorted { lhs, rhs in
            latestDate(in: lhs, sessions: eligible) > latestDate(in: rhs, sessions: eligible)
        }
    }

    /// - Input: `workspace`; `sessions`.
    /// - Output: максимальная дата обновления сессий workspace или `.distantPast`.
    /// - What: фильтрует по принадлежности и берёт max.
    /// - Dependencies: `belongs(to:)`.
    private static func latestDate(in workspace: Workspace, sessions: [ChatSession]) -> Date {
        sessions
            .filter { $0.belongs(to: workspace) }
            .map(\.updatedAt)
            .max() ?? .distantPast
    }
}

import Foundation

import MyCoderCore
import MyCoderStorage
/// A project row in the sidebar tree. Its chats are the children.
package struct SidebarProjectNode: Identifiable {
    package let workspace: Workspace
    package let sessions: [ChatSession]
    /// Sub-agent chats grouped by the chat that spawned them. They render
    /// under their parent on demand and never as independent sidebar rows.
    package let childrenByParentID: [String: [ChatSession]]
    package let isPinned: Bool

    package var id: String { workspace.id }
    package var name: String { workspace.name }

    /// Namespaced pin ID, so a project and a chat can never share a pin slot.
    package var pinID: String { SidebarPinID.project(workspace.id) }
}

/// A chat without a project. It is rendered as its own top-level row (like a
/// project row, but with a chat icon) so it never mixes into a project's
/// children.
package struct SidebarProjectlessChatNode: Identifiable {
    package let id: String
    package let title: String
    package let session: ChatSession
    /// Sub-agent chats of this project-less chat, in recency order.
    package let children: [ChatSession]
    package let isPinned: Bool

    package var pinID: String { SidebarPinID.chat(id) }
}

/// Namespaced IDs for pinned sidebar rows.
package enum SidebarPinID {
    /// - Input: id
    /// - Output: pin id
    /// - What: namespaced pin slot
    /// - Dependencies: none
    package static func project(_ id: String) -> String { "project:\(id)" }
    /// - Input: id чата.
    /// - Output: ключ `chat:<id>`.
    /// - What: единый формат id узла.
    /// - Dependencies: нет.
    package static func chat(_ id: String) -> String { "chat:\(id)" }
}

/// One top-level row of the sidebar tree.
package enum SidebarTreeItem: Identifiable {
    case project(SidebarProjectNode)
    case projectlessChat(SidebarProjectlessChatNode)

    package var id: String {
        switch self {
        case .project(let node): return "project-\(node.id)"
        case .projectlessChat(let node): return "chat-\(node.id)"
        }
    }

    package var isPinned: Bool {
        switch self {
        case .project(let node): return node.isPinned
        case .projectlessChat(let node): return node.isPinned
        }
    }

    package var title: String {
        switch self {
        case .project(let node): return node.name
        case .projectlessChat(let node): return node.title
        }
    }
}

/// Builds the sidebar tree in one pass.
///
/// Rules:
/// - every chat belongs to exactly one row (a project child or a project-less
///   top-level row), never both and never twice;
/// - project children are sorted by recent activity, so a chat only moves up
///   when something actually changed in it;
/// - pinned rows float to the top while keeping their relative order.
package enum SidebarTreeBuilder {
    /// - Input: workspace-ы, сессии по проектам, projectless-сессии, закреплённые id.
    /// - Output: дерево сайдбара.
    /// - What: собирает узлы проектов и чатов с учётом закреплений.
    /// - Dependencies: `Workspace`, `ChatSession`, `SidebarTreeBuilder`.
    package static func build(
        workspaces: [Workspace],
        sessionsByWorkspaceID: [String: [ChatSession]],
        projectlessSessions: [ChatSession],
        pinnedIDs: Set<String> = [],
        childrenByParentID: [String: [ChatSession]] = [:]
    ) -> [SidebarTreeItem] {
        var childIDs = Set<String>()
        var projectItems: [SidebarTreeItem] = []
        // Children are rendered by the view in the order given: normalise the
        // dictionary once so every project lists its sub-agents newest first.
        let sortedChildrenByParentID = childrenByParentID.mapValues { sortedChildren($0) }

        for workspace in workspaces {
            let sessions = (sessionsByWorkspaceID[workspace.id] ?? [])
                .sorted { lhs, rhs in
                    if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                    return lhs.id < rhs.id
                }
            childIDs.formUnion(sessions.map(\.id))
            projectItems.append(.project(SidebarProjectNode(
                workspace: workspace,
                sessions: sessions,
                childrenByParentID: sortedChildrenByParentID,
                isPinned: pinnedIDs.contains(SidebarPinID.project(workspace.id))
            )))
        }

        // A chat that already belongs to a project must not appear again as a
        // project-less row.
        let standalone = projectlessSessions
            .filter { !childIDs.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.id < rhs.id
            }
            .map { session in
                SidebarTreeItem.projectlessChat(SidebarProjectlessChatNode(
                    id: session.id,
                    title: session.title,
                    session: session,
                    children: sortedChildren(childrenByParentID[session.id] ?? []),
                    isPinned: pinnedIDs.contains(SidebarPinID.chat(session.id))
                ))
            }

        let all = projectItems + standalone
        let pinned = all.filter(\.isPinned)
        let unpinned = all.filter { !$0.isPinned }
        return pinned + unpinned
    }

    /// Sub-agent chats of one parent, most recent first. Children never
    /// become top-level rows, so an orphan (parent not in the visible list)
    /// simply stays out of the sidebar and remains reachable in the right
    /// panel.
    /// - Input: `children` — [ChatSession]
    /// - Output: [ChatSession]
    /// - What: Sub-agent chats of one parent, most recent first. Children never become top-level rows, so an orphan (parent not in the visible list) simply stays out of the sidebar and remains reachable in the right panel.
    /// - Dependencies: `ChatSession`
    package static func sortedChildren(_ children: [ChatSession]) -> [ChatSession] {
        children.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
    }
}

/// Persistence for pinned sidebar rows.
package enum SidebarPinStore {
    package static let defaultsKey = MyCoderDefaults.key("pinnedSidebarItems")

    /// - Input: `defaults`.
    /// - Output: множество закреплённых id.
    /// - What: читает массив по ключу.
    /// - Dependencies: `defaultsKey`.
    package static func load(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    /// - Input: id и defaults.
    /// - Output: нет.
    /// - What: пишет отсортированный массив.
    /// - Dependencies: `defaultsKey`.
    package static func save(_ ids: Set<String>, defaults: UserDefaults = .standard) {
        defaults.set(Array(ids).sorted(), forKey: defaultsKey)
    }
}

/// Selection rule for the sidebar: a row is highlighted exactly when its
/// session id equals the currently open session (user directive
/// 2026-10-30 — the sidebar must show which chat is open in the active
/// window). Shared by project chat rows and project-less chat rows so both
/// highlight consistently.
package enum SidebarSelectionLogic {
    /// - Input: id сессии и выбранной.
    /// - Output: true, если оба непустые и совпадают.
    /// - What: сравнение с защитой от пустых.
    /// - Dependencies: нет.
    package static func isSelected(sessionID: String, selectedSessionID: String?) -> Bool {
        guard !sessionID.isEmpty, let selectedSessionID, !selectedSessionID.isEmpty else {
            return false
        }
        return sessionID == selectedSessionID
    }
}

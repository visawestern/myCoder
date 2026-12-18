import Foundation

import MyCoderCore
import MyCoderStorage
package enum WorkspaceSortOrder: String, CaseIterable, Identifiable {
    case nameAsc = "Name A–Z"
    case nameDesc = "Name Z–A"
    case recentUse = "Recent use"
    case taskCount = "Task count"

    package var id: String { rawValue }
}

package enum WorkspaceViewMode: String {
    case list
    case grid
}

package enum WorkspaceFilterPreset: String, CaseIterable {
    case all = "All"
    case hasSessions = "Has sessions"
    case empty = "Empty"
}

package enum SidebarLayout {
    package static let newTaskIcon = "plus.circle"
    package static let sessionTaskIcon = "bubble.left"
    package static let workspacesExpandIcon = "arrow.up.forward.square"
    package static let workspacesFilterIcon = "line.3.horizontal.decrease"
    package static let workspacesSearchIcon = "magnifyingglass"
    package static let workspacesViewListIcon = "list.bullet"
    package static let workspacesViewGridIcon = "square.grid.2x2"
}

package enum SidebarWorkspaceLogic {

    /// - Input: проекты и запрос.
    /// - Output: проекты, чьё имя содержит запрос.
    /// - What: пустой запрос возвращает всё.
    /// - Dependencies: `Workspace`.
    package static func filtered(_ workspaces: [Workspace], query: String) -> [Workspace] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return workspaces }
        return workspaces.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }
    
    /// - Input: проекты, сессии, пресет фильтра.
    /// - Output: проекты по пресету (все/с сессиями/без).
    /// - What: switch по пресету и подсчёт сессий.
    /// - Dependencies: `sessionCount`, `WorkspaceFilterPreset`.
    package static func filteredBySessionCount(_ workspaces: [Workspace], sessions: [ChatSession], preset: WorkspaceFilterPreset) -> [Workspace] {
        switch preset {
        case .all:
            return workspaces
        case .hasSessions:
            return workspaces.filter { sessionCount(for: $0, sessions: sessions) > 0 }
        case .empty:
            return workspaces.filter { sessionCount(for: $0, sessions: sessions) == 0 }
        }
    }

    /// - Input: проекты, порядок, сессии.
    /// - Output: отсортированные проекты.
    /// - What: switch по порядку (имя, число сессий, дата).
    /// - Dependencies: `sessionCount`, `latestSessionDate`, `WorkspaceSortOrder`.
    package static func sorted(_ workspaces: [Workspace], order: WorkspaceSortOrder, sessions: [ChatSession]) -> [Workspace] {
        switch order {
        case .nameAsc:
            return workspaces.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .nameDesc:
            return workspaces.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedDescending }
        case .taskCount:
            return workspaces.sorted { sessionCount(for: $0, sessions: sessions) > sessionCount(for: $1, sessions: sessions) }
        case .recentUse:
            return workspaces.sorted {
                latestSessionDate(for: $0, sessions: sessions) > latestSessionDate(for: $1, sessions: sessions)
            }
        }
    }

    /// - Input: проект и сессии.
    /// - Output: число сессий проекта.
    /// - What: фильтрует по belongs и считает.
    /// - Dependencies: `belongs(to:)`.
    package static func sessionCount(for workspace: Workspace, sessions: [ChatSession]) -> Int {
        sessions.filter { $0.belongs(to: workspace) }.count
    }

    /// - Input: проект и сессии.
    /// - Output: максимальная дата или `.distantPast`.
    /// - What: фильтрует по belongs и берёт max updatedAt.
    /// - Dependencies: `belongs(to:)`.
    package static func latestSessionDate(for workspace: Workspace, sessions: [ChatSession]) -> Date {
        sessions
            .filter { $0.belongs(to: workspace) }
            .map(\.updatedAt)
            .max() ?? .distantPast
    }
}

#if canImport(AppKit)
import AppKit

package enum UserProfileDisplay {
    /// - Input: нет.
    /// - Output: полное имя пользователя или короткое.
    /// - What: NSFullUserName, затем NSUserName, затем «MiMo User».
    /// - Dependencies: Foundation (`NSFullUserName`, `NSUserName`).
    package static func displayName() -> String {
        let full = NSFullUserName()
        if !full.isEmpty { return full }
        let short = NSUserName()
        return short.isEmpty ? "MiMo User" : short
    }

    /// - Input: имя.
    /// - Output: 1–2 инициала.
    /// - What: первые буквы первых двух слов, иначе первые символы.
    /// - Dependencies: нет.
    package static func initials(from name: String) -> String {
        let parts = name.split(separator: " ").filter { !$0.isEmpty }
        if parts.count >= 2 {
            return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }
}
#else
package enum UserProfileDisplay {
    /// - Input: нет.
    /// - Output: «MiMo User».
    /// - What: заглушка для платформ без NSUserName.
    /// - Dependencies: нет.
    package static func displayName() -> String { "MiMo User" }
    /// - Input: имя.
    /// - Output: первые два символа в верхнем регистре.
    /// - What: упрощённые инициалы.
    /// - Dependencies: нет.
    package static func initials(from name: String) -> String {
        String(name.prefix(2)).uppercased()
    }
}
#endif

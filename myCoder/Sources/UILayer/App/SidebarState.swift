import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Состояние левого сайдбара: порядок, вид и фильтр проектов, чаты проектов, раскрытые и закреплённые строки.
///
/// Свой владелец вместо полей `AppState` (книга, п. 3.2): изменение не будит
/// подписчиков `AppState`, а представление, прочитавшее поле, следит именно
/// за ним (`@Observable`).
@MainActor
@Observable
package final class SidebarState {
    package var workspaceSortOrder: WorkspaceSortOrder = .recentUse
    package var workspaceViewMode: WorkspaceViewMode = .list
    package var workspaceFilterQuery: String = ""
    package var workspaceFilterPreset: WorkspaceFilterPreset = .all
    package var showWorkspaceSearchField: Bool = false
    package var workspacesSectionExpanded: Bool = true
    /// Chats of every project, keyed by project id. Loaded per project so the
    /// sidebar can show every project's children instead of only the selected
    /// project's (F71).
    package var sidebarProjectSessions: [String: [ChatSession]] = [:]
    /// Sub-agent chats of every loaded sidebar chat, keyed by the parent chat id.
    package var sidebarChildrenByParentID: [String: [ChatSession]] = [:]
    /// Parent chats whose sub-agent list is expanded in the sidebar.
    package var expandedSidebarChatIDs: Set<String> = []
    /// Chats that belong to no project. Each one becomes its own top-level
    /// sidebar row (F71).
    package var sidebarProjectlessSessions: [ChatSession] = []
    /// Sidebar rows pinned to the top (project ids and project-less chat ids).
    package var pinnedSidebarItemIDs: Set<String> = []

    /// - Input: нет.
    /// - Output: состояние по умолчанию.
    /// - What: значения задаёт `AppState` и его расширения.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей для кода и привязок `$appState.…` (книга, п. 3.2).
extension AppState {
    package var workspaceSortOrder: WorkspaceSortOrder {
        get { sidebar.workspaceSortOrder }
        set { sidebar.workspaceSortOrder = newValue }
    }
    package var workspaceViewMode: WorkspaceViewMode {
        get { sidebar.workspaceViewMode }
        set { sidebar.workspaceViewMode = newValue }
    }
    package var workspaceFilterQuery: String {
        get { sidebar.workspaceFilterQuery }
        set { sidebar.workspaceFilterQuery = newValue }
    }
    package var workspaceFilterPreset: WorkspaceFilterPreset {
        get { sidebar.workspaceFilterPreset }
        set { sidebar.workspaceFilterPreset = newValue }
    }
    package var showWorkspaceSearchField: Bool {
        get { sidebar.showWorkspaceSearchField }
        set { sidebar.showWorkspaceSearchField = newValue }
    }
    package var workspacesSectionExpanded: Bool {
        get { sidebar.workspacesSectionExpanded }
        set { sidebar.workspacesSectionExpanded = newValue }
    }
    package var sidebarProjectSessions: [String: [ChatSession]] {
        get { sidebar.sidebarProjectSessions }
        set { sidebar.sidebarProjectSessions = newValue }
    }
    package var sidebarChildrenByParentID: [String: [ChatSession]] {
        get { sidebar.sidebarChildrenByParentID }
        set { sidebar.sidebarChildrenByParentID = newValue }
    }
    package var expandedSidebarChatIDs: Set<String> {
        get { sidebar.expandedSidebarChatIDs }
        set { sidebar.expandedSidebarChatIDs = newValue }
    }
    package var sidebarProjectlessSessions: [ChatSession] {
        get { sidebar.sidebarProjectlessSessions }
        set { sidebar.sidebarProjectlessSessions = newValue }
    }
    package var pinnedSidebarItemIDs: Set<String> {
        get { sidebar.pinnedSidebarItemIDs }
        set { sidebar.pinnedSidebarItemIDs = newValue }
    }
}

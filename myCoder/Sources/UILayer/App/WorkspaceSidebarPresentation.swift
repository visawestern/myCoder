import Observation
import MyCoderCore
import MyCoderServices

/// Ephemeral presentation controls of a single workspace sidebar. The same
/// project and chat records can be shown through different controls in each
/// window. This owner never changes the active project/chat or writes settings.
@MainActor
@Observable
package final class WorkspaceSidebarPresentation {
    package var workspaceSortOrder: WorkspaceSortOrder = .recentUse
    package var workspaceViewMode: WorkspaceViewMode = .list
    package var workspaceFilterQuery = ""
    package var workspaceFilterPreset: WorkspaceFilterPreset = .all
    package var showWorkspaceSearchField = false
    package var workspacesSectionExpanded = true
    package var showWorkspacesOverview = false
    package var showArchivePopover = false

    package init() {}

    /// - Input: either overview button in this sidebar's header.
    /// - Output: the overview is presented in this window only.
    /// - What: opens the passive sheet without changing project/chat selection.
    /// - Dependencies: none.
    package func openWorkspacesOverview() {
        showWorkspacesOverview = true
    }

    /// - Input: a user activation of either workspace search button.
    /// - Output: the search field toggles in this sidebar only.
    /// - What: closing search also clears this sidebar's query.
    /// - Dependencies: none.
    package func toggleSearch() {
        showWorkspaceSearchField.toggle()
        if !showWorkspaceSearchField { workspaceFilterQuery = "" }
    }

    /// - Input: already-visible projects and the known chat rows.
    /// - Output: project rows for this sidebar only.
    /// - What: applies the existing name, session-count and sort behavior.
    /// - Dependencies: SidebarWorkspaceLogic.
    package func projects(from visible: [Workspace], knownSessions: [ChatSession]) -> [Workspace] {
        let named = SidebarWorkspaceLogic.filtered(visible, query: workspaceFilterQuery)
        let matching = SidebarWorkspaceLogic.filteredBySessionCount(
            named, sessions: knownSessions, preset: workspaceFilterPreset)
        return SidebarWorkspaceLogic.sorted(matching, order: workspaceSortOrder, sessions: knownSessions)
    }
}

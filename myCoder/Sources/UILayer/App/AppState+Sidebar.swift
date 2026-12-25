import Foundation
import SwiftUI
import AppKit

/// Сайдбар: рабочие области, чаты, закрепление.
extension AppState {
    
    package var displayedWorkspaces: [Workspace] {
        displayedWorkspaces(presentation: sidebar.presentation)
    }

    /// - Input: the passive controls of the sidebar drawing this list.
    /// - Output: the shared projects, filtered and sorted for that window.
    /// - What: uses the same data projection as the sidebar tree.
    /// - Dependencies: sidebarKnownSessions, sidebarWorkspaces.
    package func displayedWorkspaces(presentation: WorkspaceSidebarPresentation) -> [Workspace] {
        displayedWorkspaces(presentation: presentation, selectedPath: selectedWorkspace?.path)
    }

    /// - Input: passive presentation and the exact displayed scene project path.
    /// - Output: same shared workspace data, filtered for the displayed scene.
    /// - What: no backend selection or filesystem lookup.
    /// - Dependencies: existing known sessions and archive visibility.
    package func displayedWorkspaces(presentation: WorkspaceSidebarPresentation, selectedPath: String?) -> [Workspace] {
        sidebarWorkspaces(knownSessions: sidebarKnownSessions, presentation: presentation, selectedPath: selectedPath)
    }

    /// - Input: authoritative copies of chats and the drawing window's presentation.
    /// - Output: visible projects in the configured order.
    /// - What: reuses the same chat projection as the tree.
    /// - Dependencies: WorkspaceArchiveVisibilityLogic, SidebarWorkspaceLogic.
    private func sidebarWorkspaces(
        knownSessions: [ChatSession], presentation: WorkspaceSidebarPresentation, selectedPath: String?
    ) -> [Workspace] {
        let visible = WorkspaceArchiveVisibilityLogic.visible(
            workspaces,
            registry: projectRegistryEntries,
            selectedPath: selectedPath
        )
        return presentation.projects(from: visible, knownSessions: knownSessions)
    }

    /// Every chat the sidebar knows about: all projects' chats plus the
    /// project-less ones. Used for the sidebar's filters and sorting, so a
    /// non-selected project is not counted as empty (F71).
    package var sidebarKnownSessions: [ChatSession] {
        sidebarKnownSessions(using: sidebarProjectRows)
    }

    private var sidebarProjectRows: [String: [ChatSession]] {
        var projectRows = sidebarProjectSessions
        if let id = selectedWorkspace?.id, let cached = projectRows[id] {
            projectRows[id] = liveSidebarRows(for: id, cached: cached)
        }
        return projectRows
    }

    /// - Input: sidebar snapshots after resolving loaded rows of the selected project.
    /// - Output: one record for each known chat ID.
    /// - What: preserves the existing projectless override while sharing the tree's project rows.
    /// - Dependencies: sessions, sidebarProjectlessSessions.
    private func sidebarKnownSessions(using projectRows: [String: [ChatSession]]) -> [ChatSession] {
        var byID: [String: ChatSession] = [:]
        for session in sessions { byID[session.id] = session }
        for projectSessions in projectRows.values {
            for session in projectSessions { byID[session.id] = session }
        }
        for session in sidebarProjectlessSessions { byID[session.id] = session }
        return Array(byID.values)
    }

    /// The sidebar tree: projects (with their chats) plus one top-level row
    /// per chat without a project. Built in a single pass so every chat has
    /// exactly one parent (F71).
    package var sidebarTreeItems: [SidebarTreeItem] {
        sidebarTreeItems(presentation: sidebar.presentation)
    }

    /// - Input: the passive controls of the sidebar drawing this tree.
    /// - Output: the common sidebar data projected for this window.
    /// - What: filters project branches; projectless chats are unaffected.
    /// - Dependencies: sidebarProjectRows, SidebarTreeBuilder.
    package func sidebarTreeItems(presentation: WorkspaceSidebarPresentation) -> [SidebarTreeItem] {
        sidebarTreeItems(presentation: presentation, selectedPath: selectedWorkspace?.path)
    }

    /// - Input: passive presentation and exact displayed project path.
    /// - Output: the same shared row projection scoped to visible project filter.
    /// - What: no active project/chat change or new storage call.
    /// - Dependencies: sidebarProjectRows and SidebarTreeBuilder.
    package func sidebarTreeItems(presentation: WorkspaceSidebarPresentation, selectedPath: String?) -> [SidebarTreeItem] {
        let projectRows = sidebarProjectRows
        let workspaces = sidebarWorkspaces(
            knownSessions: sidebarKnownSessions(using: projectRows), presentation: presentation, selectedPath: selectedPath)
        return SidebarTreeBuilder.build(
            workspaces: workspaces,
            sessionsByWorkspaceID: projectRows,
            projectlessSessions: sidebarProjectlessSessions,
            pinnedIDs: pinnedSidebarItemIDs,
            childrenByProjectPath: sidebar.projectChildrenByPath,
            standaloneChildrenByParentID: sidebar.standaloneChildrenByParentID
        )
    }

    /// Chats of one project for the sidebar. The selected project answers
    /// from the in-memory list, other projects from their own database.
    /// - Input: workspace
    /// - Output: that project's chats
    /// - What: selected project answers from memory, others from their DB cache
    /// - Dependencies: sidebarProjectSessions, sessions
    package func sidebarSessions(for workspace: Workspace) -> [ChatSession] {
        if let cached = sidebarProjectSessions[workspace.id] {
            return liveSidebarRows(for: workspace.id, cached: cached)
        }
        return sessions.filter { $0.belongs(to: workspace) }
    }

    /// - Input: the project ID and its cached sidebar membership.
    /// - Output: sidebar rows with fresh values for matching loaded chats.
    /// - What: the selected project's loaded records win without moving, adding or dropping a cached row.
    /// - Dependencies: selectedWorkspace, sessions, ChatSession.belongs.
    private func liveSidebarRows(for projectID: String, cached: [ChatSession]) -> [ChatSession] {
        guard let workspace = selectedWorkspace, workspace.id == projectID, !cached.isEmpty else { return cached }
        let liveByID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return cached.map { snapshot in
            guard let live = liveByID[snapshot.id], live.parentSessionID == snapshot.parentSessionID,
                  live.directory == workspace.path || live.belongs(to: workspace) else { return snapshot }
            return live
        }
    }

    /// Load one project's chats for the sidebar (once per project). The same
    /// read also fills the sub-agent children cache, so a chat with children
    /// can show its disclosure immediately.
    /// - Input: workspace, force
    /// - Output: the pending fill, or nil when the tree is already cached.
    /// - What: one project read fills chats and sub-agent children
    /// - Dependencies: DatabaseBridge.readProjectSessionTree, SidebarState
    @MainActor
    @discardableResult
    package func loadSidebarSessions(for workspace: Workspace, force: Bool = false) -> Task<Void, Never>? {
        let path = workspace.path
        let id = workspace.id
        guard WorkspaceChatListRead.needsSidebarTreeRead(
            hasRoots: sidebarProjectSessions[id] != nil,
            hasChildren: sidebar.projectChildrenByPath[path] != nil, force: force
        ) else { return nil }
        let deferred = sidebar.localStartupReads.shouldWait(force: force)
        return Task { @MainActor in
            var target = workspace
            var mustRead = force
            if deferred {
                guard await sidebar.localStartupReads.waitUntilReady(), !Task.isCancelled,
                      let current = WorkspaceChatListRead.deferredSidebarTarget(
                          requested: workspace, workspaces: workspaces
                      ) else { return }
                target = current.workspace
                mustRead = current.force
            }
            // A queued mount may have been satisfied by the startup snapshot.
            // A relink uses the currently registered path and a fresh read.
            let id = target.id
            let path = target.path
            guard let tree = WorkspaceChatListRead.readSidebarTreeIfNeeded(
                hasRoots: sidebarProjectSessions[id] != nil,
                hasChildren: sidebar.projectChildrenByPath[path] != nil, force: mustRead,
                read: { self.databaseBridge.readProjectSessionTree(projectId: path) }
            ) else { return }
            sidebarProjectSessions[id] = tree.roots
            // Absence in a complete read removes the old disclosure; never
            // merge a new owner's snapshot into another project's children.
            sidebar.projectChildrenByPath[path] = tree.childrenByParentID
        }
    }

    /// Re-read the selected project's chats after a sub-agent changed, so the
    /// sidebar shows fresh child statuses without a relaunch.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Re-read the selected project's chats after a sub-agent changed, so the sidebar shows fresh child statuses without a relaunch.
    /// - Dependencies: нет
    package func reloadSidebarChildrenForSelectedProject() {
        if let workspace = selectedWorkspace {
            loadSidebarSessions(for: workspace, force: true)
        } else {
            refreshSidebarProjectlessSessions()
        }
    }

    /// Expand or collapse the sub-agent list of one sidebar chat.
    @MainActor
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Expand or collapse the sub-agent list of one sidebar chat.
    /// - Dependencies: `SidebarChatExpansionStore.save`
    package func toggleSidebarChatExpansion(_ sessionID: String) {
        if expandedSidebarChatIDs.contains(sessionID) {
            expandedSidebarChatIDs.remove(sessionID)
        } else {
            expandedSidebarChatIDs.insert(sessionID)
        }
        SidebarChatExpansionStore.save(expandedSidebarChatIDs, defaults: defaults)
    }

    /// Clear all cached sidebar chats. Used after a full database reset so the
    /// sidebar cannot keep showing chats that no longer exist (bug report
    /// 2026-10-30).
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Clear all cached sidebar chats. Used after a full database reset so the sidebar cannot keep showing chats that no longer exist (bug report 2026-10-30).
    /// - Dependencies: нет
    package func clearSidebarSessionCaches() {
        sidebarProjectSessions = [:]
        sidebarProjectlessSessions = []
        sidebar.projectChildrenByPath = [:]
        sidebar.standaloneChildrenByParentID = [:]
    }

    /// Store one project's chats for the sidebar tree.
    @MainActor
    /// - Input: `projectID` — String, `sessions` — [ChatSession]
    /// - Output: нет
    /// - What: Store one project's chats for the sidebar tree.
    /// - Dependencies: `ChatSession`
    package func updateSidebarSessions(projectID: String, sessions: [ChatSession]) {
        sidebarProjectSessions[projectID] = sessions
    }

    /// Store the chats that belong to no project.
    @MainActor
    /// - Input: `sessions` — [ChatSession]
    /// - Output: нет
    /// - What: Store the chats that belong to no project.
    /// - Dependencies: `ChatSession`
    package func updateSidebarProjectlessSessions(_ sessions: [ChatSession]) {
        sidebarProjectlessSessions = sessions
    }

    /// Reload the chats that belong to no project.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Reload the chats that belong to no project.
    /// - Dependencies: нет
    package func refreshSidebarProjectlessSessions() {
        let tree = databaseBridge.loadStandaloneSessionTree()
        sidebarProjectlessSessions = tree.roots
        sidebar.standaloneChildrenByParentID = tree.childrenByParentID
    }

    /// Pin or unpin a sidebar row (project or project-less chat).
    @MainActor
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Pin or unpin a sidebar row (project or project-less chat).
    /// - Dependencies: `SidebarPinStore.save`
    package func toggleSidebarPin(id: String) {
        if pinnedSidebarItemIDs.contains(id) {
            pinnedSidebarItemIDs.remove(id)
        } else {
            pinnedSidebarItemIDs.insert(id)
        }
        SidebarPinStore.save(pinnedSidebarItemIDs, defaults: defaults)
    }

    /// Reload the global project registry after Storage/Archive mutations so
    /// the sidebar reflects the action immediately instead of requiring a
    /// relaunch. Unknown registry rows remain non-destructive to workspaces.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Reload this window's project registry so the sidebar reflects Storage/Archive mutations without a relaunch.
    /// - Dependencies: `ProjectRegistryStore.load`, `databaseBridge`
    package func refreshProjectRegistry() {
        projectRegistryEntries = ProjectRegistryStore.load(store: databaseBridge.db)
    }

    package var userDisplayName: String { UserProfileDisplay.displayName() }

    package var userInitials: String { UserProfileDisplay.initials(from: userDisplayName) }
}

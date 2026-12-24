import Foundation
import MyCoderCore
import MyCoderStorage

/// Passive local chat-list read used by the scene. It has no preference,
/// window, network or execution owner; the caller applies each returned
/// projection and retains its existing post-publication selection guards.
package enum WorkspaceChatListRead {
    package enum Outcome {
        case ignored
        case standalone([ChatSession])
        case unavailable(Workspace)
        case project(Workspace, [ChatSession], DatabaseBridge.SessionTreeSnapshot?, [ChatSession])
    }

    /// - Input: selected workspace and the current project registry.
    /// - Output: the startup read target, or nil for the existing standalone merge fallback.
    /// - What: recognizes an actual registry entry or the projectless group.
    /// - Dependencies: ChatSession.standaloneProjectKey.
    package static func restoredProjectID(selectedWorkspace: Workspace?, workspaces: [Workspace]) -> String? {
        guard let workspace = selectedWorkspace,
              workspace.id == ChatSession.standaloneProjectKey
                || workspaces.contains(where: { $0.id == workspace.id && $0.path == workspace.path }) else {
            return nil
        }
        return workspace.id
    }

    /// - Input: requested project, selection receipt, current snapshot, tree requirement and the scene's database.
    /// - Output: no read, standalone rows, an unavailable tree or the local project projection.
    /// - What: selects the existing SQL read path and keeps project roots plus projectless rows.
    /// - Dependencies: WorkspaceSelectionLogic, DatabaseBridge.
    package static func load(
        projectID: String, selectionGeneration: UUID?, currentVisit: UUID,
        selectedWorkspace: Workspace?, workspaces: [Workspace], seedSidebarTree: Bool,
        database: DatabaseBridge
    ) -> Outcome {
        if let selectionGeneration, selectionGeneration != currentVisit { return .ignored }

        guard projectID != ChatSession.standaloneProjectKey,
              let workspace = workspaces.first(where: { $0.id == projectID || $0.path == projectID }) else {
            return .standalone(database.loadStandaloneSessions())
        }

        // Match both ID and location: a project may have been relinked.
        guard selectedWorkspace?.path == workspace.path,
              WorkspaceSelectionLogic.shouldApplyLoadedSessions(
                  selectedID: selectedWorkspace?.id, loadedID: workspace.id
              ) else { return .ignored }

        let tree: DatabaseBridge.SessionTreeSnapshot?
        let rows: [ChatSession]
        if seedSidebarTree {
            // The mounted sidebar needs the same successful snapshot, including
            // the distinctions between strict roots and the existing sidebar tree.
            guard let stored = database.readProjectSessionTree(projectId: workspace.path) else {
                return .unavailable(workspace)
            }
            tree = stored
            rows = stored.roots.filter { $0.parentSessionID == nil }
        } else {
            tree = nil
            rows = database.loadSessions(projectId: workspace.path)
        }

        // Project rows win over duplicates in the stored projectless list.
        // Read both through the ordinary bridge (including its error reporting).
        let standalone = database.loadStandaloneSessions().filter { stored in
            !rows.contains(where: { loaded in loaded.id == stored.id })
        }
        return .project(workspace, rows, tree, standalone)
    }

    /// - Input: the deferred mount's workspace and the current local registry.
    /// - Output: current owner, with a fresh-read requirement if its path changed.
    /// - What: skips a removed project and never applies the old path after startup completed.
    /// - Dependencies: the current project registry.
    package static func deferredSidebarTarget(
        requested: Workspace, workspaces: [Workspace]
    ) -> (workspace: Workspace, force: Bool)? {
        guard let current = workspaces.first(where: { $0.id == requested.id }) else { return nil }
        return (current, current.path != requested.path)
    }

    /// - Input: presence of both cached tree components and an explicit refresh flag.
    /// - Output: whether the sidebar must read the local chat tree.
    /// - What: distinguishes a successful empty tree from a cache miss or failed read.
    /// - Dependencies: previous root and child-map cache entries.
    package static func needsSidebarTreeRead(hasRoots: Bool, hasChildren: Bool, force: Bool) -> Bool {
        force || !hasRoots || !hasChildren
    }

    /// - Input: current cache presence, refresh flag and the existing synchronous read operation.
    /// - Output: a newly read tree, or nil when already cached or the reader failed.
    /// - What: rechecks readiness at the time a queued sidebar read actually runs.
    /// - Dependencies: needsSidebarTreeRead.
    package static func readSidebarTreeIfNeeded(
        hasRoots: Bool, hasChildren: Bool, force: Bool,
        read: () -> DatabaseBridge.SessionTreeSnapshot?
    ) -> DatabaseBridge.SessionTreeSnapshot? {
        guard needsSidebarTreeRead(hasRoots: hasRoots, hasChildren: hasChildren, force: force) else {
            return nil
        }
        return read()
    }

    /// - Input: currently displayed rows, cached roots for the requested project ID and that workspace.
    /// - Output: previous rows whose owner and root role can still be confirmed.
    /// - What: a failed startup read cannot make the previous project's rows visible in another project.
    /// - Dependencies: ChatSession.belongs.
    package static func retainingRowsAfterFailure(
        displayed: [ChatSession], cached: [ChatSession], workspace: Workspace
    ) -> [ChatSession] {
        let knownIDs = Set(cached.filter {
            $0.parentSessionID == nil && $0.belongs(to: workspace)
        }.map(\.id))
        return displayed.filter { session in
            session.parentSessionID == nil && (
                session.directory == ChatSession.standaloneProjectKey
                    || (knownIDs.contains(session.id) && session.belongs(to: workspace))
            )
        }
    }
}

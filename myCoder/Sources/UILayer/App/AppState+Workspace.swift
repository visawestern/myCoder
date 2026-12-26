import Foundation
import SwiftUI
import AppKit

/// Выбор рабочей области и чата.
extension AppState {
    
    /// - Input: `workspace`.
    /// - Output: сессии проекта, свежие сверху.
    /// - What: фильтрует по принадлежности и сортирует по updatedAt.
    /// - Dependencies: `belongs(to:)`, `ChatSession`.
    package func sessions(for workspace: Workspace) -> [ChatSession] {
        sessions
            .filter { $0.belongs(to: workspace) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Restore the last opened project at startup (user directive 2026-09-08).
    /// Primary restoration keeps the legacy fallback. Secondary scenes
    /// only restore an existing project explicitly saved by that scene.
    @MainActor
    /// - Input: whether the selection itself should load its chats.
    /// - Output: none.
    /// - What: restores the saved workspace; startup may own the load separately.
    /// - Dependencies: WorkspaceRestoreLogic, selectWorkspace.
    package func restoreLastWorkspace(reloadSessions: Bool = true) {
        guard selectedWorkspace == nil else { return }
        let savedID = defaults.string(forKey: windowPersistence.key(.lastWorkspaceID))
        switch windowPersistence {
        case .primary:
            guard let workspace = WorkspaceRestoreLogic.restore(
                workspaces: workspaces,
                savedID: savedID
            ) else { return }
            selectWorkspace(workspace, reloadSessions: reloadSessions)
        case .scene:
            if savedID == ChatSession.standaloneProjectKey {
                selectWorkspace(standaloneWorkspace, reloadSessions: reloadSessions)
            } else if let savedID, let workspace = workspaces.first(where: { $0.id == savedID }) {
                selectWorkspace(workspace, reloadSessions: reloadSessions)
            }
        }
    }

    /// - Input: workspace и флаг перезагрузки.
    /// - Output: нет.
    /// - What: запоминает выбор, сохраняет его в defaults, восстанавливает визард и грузит сессии.
    /// - Dependencies: `restoreSpecWizardGate`, `defaults`, `sessions(for:)`.
    package func selectWorkspace(_ workspace: Workspace, reloadSessions: Bool = true) {
        let previous = selectedWorkspace
        selectedWorkspace = workspace
        // User directive 2026-09-08: reopen the last project on app launch.
        defaults.set(workspace.id, forKey: windowPersistence.key(.lastWorkspaceID))
        restoreSpecWizardGate(for: workspace)
        // The synthetic "Chats" group is not a project: there is no project
        // database to load, so wiping here strands the list until the next
        // restart (the "+" on a project-less chat did exactly this). Merge
        // standalone rows synchronously instead.
        if workspace.id == ChatSession.standaloneProjectKey {
            selectedSession = nil
            if reloadSessions {
                sessions = databaseBridge.loadStandaloneSessions()
            }
            return
        }
        let changed = previous?.path != workspace.path || WorkspaceSelectionLogic.shouldReloadSessions(
            previousID: previous?.id, newID: workspace.id
        )
        guard reloadSessions, !workspace.id.isEmpty, changed else {
            return
        }

        // Do not show the previous project's sessions while the new project's
        // database is loading. ChatPanel observes the nil selection and clears
        // its message store before the new session list arrives.
        selectedSession = nil
        sessions = []
        currentSteps = []
        vcsChanges = []
        sessionGitTotals = SessionGitTotals(additions: 0, deletions: 0)
        let selectionGeneration = tabs.workspaceSelectionGeneration
        Task { @MainActor [weak self] in
            await self?.loadSessionsFromDatabase(projectId: workspace.id, selectionGeneration: selectionGeneration)
        }
    }

    /// - Input: сессия.
    /// - Output: нет.
    /// - What: removes a confirmed-deleted cached row; unavailable storage
    ///   keeps the cached row and existing selection available for retry.
    /// - Dependencies: databaseBridge.sessionExistence, SessionSelectionGuardLogic.
    package func selectSession(_ session: ChatSession) {
        selectSession(session, afterStableSelection: nil)
    }

    /// - Input: the same chat and an optional diagnostic completion.
    /// - Output: the original action; observation only after this selection survives.
    /// - What: an Observation callback can synchronously leave and return to the
    ///   same chat. Never let a post-return ID comparison certify that different visit.
    /// - Dependencies: original selection receipt and passive backend ownership epoch.
    func selectSession(_ session: ChatSession, afterStableSelection: (() -> Void)?) {
        // A sidebar cache can outlive the chat it points at (deleted through
        // the API, another window, or an older build). Selecting such a row
        // used to open a permanently empty chat; drop the row instead.
        switch SessionSelectionGuardLogic.decision(
            sessionIsInMemory: sessions.contains { $0.id == session.id },
            sessionExistsInStore: databaseBridge.sessionExistence(id: session.id)
        ) {
        case .proceed:
            break
        case .removeStaleRow:
            removeSessionFromInMemoryState(id: session.id)
            shellActionNotice = "This chat no longer exists — it was removed from the list."
            shellActionNoticeTone = .error
            MyCoderAPIServer.appendLog("🗑 removed stale sidebar chat: id=\(session.id)")
            return
        case .storageUnavailable:
            shellActionNotice = L.t("Chat storage is unavailable. Try again later.")
            shellActionNoticeTone = .warning
            return
        }
        // Navigation can come from a sidebar snapshot captured before a rename,
        // context-mode update, or project binding. Use the current record if loaded.
        let current = sessionRecords.record(for: session.id) ?? session
        if let workspace = workspaces.first(where: { current.belongs(to: $0) }) {
            selectWorkspace(workspace)
        } else if current.directory == ChatSession.standaloneProjectKey,
                  selectedWorkspace?.id != ChatSession.standaloneProjectKey {
            // Чат без проекта не принадлежит ни одному проекту: без этого
            // оставался прежний проект (его плашка в шапке, его визард) на
            // любом пути выбора — сайдбар, вкладка, REST, уведомление.
            selectNoProject()
        }
        // A synchronous Observation reader can navigate while the selection
        // signal is delivered. Only this exact revision may continue restoring
        // display and persistence for the selected chat.
        // Project ownership is already set by the original selection path.
        // Capture it before the chat write can synchronously notify readers.
        let diagnosticProjectEpoch = afterStableSelection.map { _ in workspaceSceneProjectOwnershipEpoch }
        guard let receipt = selectSessionRecord(current), let selected = selectedSession else { return }
        // Чат визарда показывает свой незаконченный визард.
        presentSpecWizardIfWizardChat(selected)
        guard sessionRecords.isCurrent(receipt) else { return }
        restoreSelection(for: selected)
        guard sessionRecords.isCurrent(receipt) else { return }
        // Restore the chat's plan from the program database instead of
        // clearing it: a relaunch used to show "Нет шагов" for a chat whose
        // checklist was already built (user directive 2026-11-13).
        let restoredSteps = steps(for: selected.id)
        guard sessionRecords.isCurrent(receipt) else { return }
        stepsBySessionID[ContextSessionStatusLogic.key(selected.id)] = restoredSteps
        guard sessionRecords.isCurrent(receipt) else { return }
        vcsChanges = []
        guard sessionRecords.isCurrent(receipt) else { return }
        sessionGitTotals = SessionGitTotals(additions: 0, deletions: 0)
        guard sessionRecords.isCurrent(receipt) else { return }
        refreshSubagentSessions()
        guard sessionRecords.isCurrent(receipt) else { return }
        let selectedID = selected.id
        scheduleGitRefresh(sessionID: selectedID)

        // Recheck when queued: never unarchive a superseded selection.
        Task { @MainActor [weak self] in
            guard let self, self.sessionRecords.isCurrent(receipt) else { return }
            try? self.databaseBridge.db.unarchiveSession(id: selectedID) // best-effort: it may have been deleted after selection.
        }
        if let afterStableSelection, let diagnosticProjectEpoch, receipt.changed,
           sessionRecords.isCurrent(receipt),
           workspaceSceneProjectOwnershipEpoch == diagnosticProjectEpoch,
           sessionRecords.ownershipEpoch == receipt.ownershipEpoch {
            afterStableSelection()
        }
    }

    /// Reload the sub-agent list for the selected chat from its own store.
    ///
    /// A normal chat lists its own children. A child chat lists its SIBLINGS
    /// and remembers the parent, so opening a sub-agent does not empty the
    /// section and the back breadcrumb can return to the parent.
    /// - Input: нет
    /// - Output: нет
    /// - What: Reload the sub-agent list for the selected chat from its own store.
    /// - Dependencies: `ChatSession.standaloneProjectKey`, `SubagentListLogic.parentSession`, `SubagentListLogic.childrenParentID`
    package func refreshSubagentSessions() {
        guard let session = selectedSession else {
            subagentSessions = []
            subagentParentSession = nil
            return
        }
        let projectKey = selectedWorkspace?.id ?? ChatSession.standaloneProjectKey
        subagentParentSession = SubagentListLogic.parentSession(for: session, in: sessions)
        subagentSessions = databaseBridge.loadChildSessions(
            parentID: SubagentListLogic.childrenParentID(for: session),
            projectKey: projectKey
        )
    }

    /// - Input: прежний проект.
    /// - Output: нет.
    /// - What: перезапускает индекс файлов при смене проекта, проверяет базу
    ///   нового проекта на целостность и ведёт историю переходов «назад/
    ///   вперёд» (обрезка хвоста и добавление — под замком).
    /// - Dependencies: `ProjectFileIndexWatcherLifecycleLogic`,
    ///   `ProjectOpenIntegrity`, `navigationLock`.
    func selectedWorkspaceDidChange(from previous: Workspace?) {
        if ProjectFileIndexWatcherLifecycleLogic.shouldRestart(
            oldProjectPath: previous?.path,
            newProjectPath: selectedWorkspace?.path
        ) {
            updateProjectFileIndexWatcher(for: selectedWorkspace)
        }
        let path = selectedWorkspace?.path
        if previous?.path != path {
            let selection = UUID()
            git.projectIntegritySelection = selection
            projectIntegrityAlert = nil
            if let path {
                let home = registryHomeDirectory
                Task.detached(priority: .utility) {
                    if case .corrupt(let message) = ProjectOpenIntegrity.checkOnOpen(projectPath: path, homeDirectory: home) {
                        let alert = ProjectIntegrityAlert(
                            projectPath: path, homeDirectory: home, selection: selection, message: message
                        )
                        await MainActor.run {
                            guard alert.isCurrent(self.git.projectIntegritySelection) else { return }
                            self.projectIntegrityAlert = alert
                        }
                    }
                }
            }
        }
        guard let workspace = selectedWorkspace else { return }

        navigationLock.lock()
        defer { navigationLock.unlock() }
        guard !isNavigatingHistory,
              let visit = ProjectNavigationBranch.visit(workspace, in: navigationHistory, at: navigationIndex) else {
            return
        }
        navigationHistory = visit.history
        if navigationIndex != visit.index { navigationIndex = visit.index }
    }
}

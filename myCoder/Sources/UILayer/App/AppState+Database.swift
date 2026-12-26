// DatabaseManager integration extension for AppState
import Foundation
import AppKit
import UniformTypeIdentifiers

extension AppState {
    
    /// Получить доступ к DatabaseBridge
    package var db: DatabaseBridge {
        databaseBridge
    }
    
    /// Restore this scene from already opened storage. Process recovery
    /// (migrations, maintenance, interrupted goals) is owned by AppEntry.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Restore the current scene from its database without replaying process launch recovery.
    /// - Dependencies: loadProjectsFromDatabase, restoreLastWorkspace, WorkspaceChatListRead, loadSessionsFromDatabase.
    package func initializeDatabase() async {
        await loadProjectsFromDatabase()
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: projects loaded")

        // Startup owns the one awaited chat-list load. Normal workspace
        // selection still queues its refresh; restoration here must not.
        restoreLastWorkspace(reloadSessions: false)
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: workspace restored")

        if let projectID = WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: selectedWorkspace, workspaces: workspaces
        ) {
            // The project loader already merges the stored standalone rows.
            let visit = tabs.workspaceSelectionGeneration
            await loadSessionsFromDatabase(projectId: projectID, selectionGeneration: visit,
                                           seedSidebarTree: true)
        } else {
            // Fresh start, or a selection no longer present in the registry.
            loadStandaloneSessionsIntoState()
        }
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: done, sessions=\(sessions.count)")

       AppLog.append("✅ Database initialized successfully")
    }
    
    /// Загрузить проекты из локальной БД
    @MainActor
    /// - Input: при возврате фокуса сохранить задачи неизменившихся проектов.
    /// - Output: нет
    /// - What: Загрузить проекты из локальной БД
    /// - Dependencies: `Workspace`, `AppLog.append`, `Loaded`
    package func loadProjectsFromDatabase(preservingTasks: Bool = false) async {
        guard let projects = db.loadProjectsIfAvailable() else { return }
        let previous = Dictionary((preservingTasks ? workspaces : []).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        
        // Convert to Workspace format (tasks will be populated from sessions)
        let workspacesList = projects.map { project in
            Workspace(
                id: project.id,
                name: project.name,
                path: project.path,
                branch: project.branch,
                tasks: previous[project.id].flatMap { $0.path == project.path ? $0.tasks : nil } ?? []
            )
        }
        
        self.workspaces = workspacesList
        self.refreshProjectRegistry()
        
       AppLog.append("✅ Loaded \(projects.count) projects from database")
    }
    
    /// Загрузить сессии проекта из БД
    @MainActor
    /// - Input: project ID or path, optional selection receipt, and whether startup needs the sidebar tree.
    /// - Output: none.
    /// - What: refreshes the current workspace without overwriting it with a stale projection.
    /// - Dependencies: WorkspaceChatListRead, WorkspaceTask.
    package func loadSessionsFromDatabase(projectId: String, selectionGeneration: UUID? = nil,
                                          seedSidebarTree: Bool = false) async {
        let visit = tabs.workspaceSelectionGeneration
        let result = WorkspaceChatListRead.load(
            projectID: projectId, selectionGeneration: selectionGeneration, currentVisit: visit,
            selectedWorkspace: selectedWorkspace, workspaces: workspaces,
            seedSidebarTree: seedSidebarTree, database: db
        )
        switch result {
        case .ignored:
            return
        case .standalone(let standalone):
            // Keep the independent sidebar list fresh, but only show the
            // standalone fallback in the main list when no project owns it.
            if selectedWorkspace == nil || selectedWorkspace?.id == ChatSession.standaloneProjectKey {
                sessions = standalone
            }
            guard tabs.workspaceSelectionGeneration == visit else { return }
            updateSidebarProjectlessSessions(standalone)
        case .unavailable(let targetWorkspace):
            // A failed read is not an empty project. A first failed visit
            // must not inherit the previous project's displayed sessions.
            guard tabs.workspaceSelectionGeneration == visit else { return }
            let displayed = sessions
            let retained = WorkspaceChatListRead.retainingRowsAfterFailure(
                displayed: displayed, cached: sidebarProjectSessions[targetWorkspace.id] ?? [],
                workspace: targetWorkspace
            )
            if retained.count != displayed.count {
                sessions = retained
            }
            guard tabs.workspaceSelectionGeneration == visit else { return }
            loadStandaloneSessionsIntoState()
        case let .project(targetWorkspace, loadedSessions, sidebarTree, standalone):
            self.sessions = loadedSessions + standalone
            // Synchronous observers can relink or leave and return before the next projection.
            guard tabs.workspaceSelectionGeneration == visit else { return }
            self.updateSidebarSessions(projectID: targetWorkspace.id, sessions: sidebarTree?.roots ?? loadedSessions)
            guard tabs.workspaceSelectionGeneration == visit else { return }
            if let sidebarTree {
                sidebar.projectChildrenByPath[targetWorkspace.path] = sidebarTree.childrenByParentID
                guard tabs.workspaceSelectionGeneration == visit else { return }
            }
            self.updateSidebarProjectlessSessions(standalone)

            // Convert sessions only while the original workspace still owns this projection.
            guard tabs.workspaceSelectionGeneration == visit else { return }
            if let index = workspaces.firstIndex(where: { $0.id == targetWorkspace.id && $0.path == targetWorkspace.path }) {
                let tasks = loadedSessions.map { session in
                    WorkspaceTask(
                        id: session.id,
                        title: session.title,
                        status: .inProgress,
                        duration: nil
                    )
                }
                workspaces[index].tasks = tasks
            }
        }
    }
    
    /// Создать новый проект/workspace в БД
    @MainActor
    /// - Input: `id` — String, `name` — String, `path` — String, `gitRemote` — String?, `gitBranch` — String?
    /// - Output: whether the project can be selected in this window.
    /// - What: publish the shared catalog only after a successful database write.
    /// - Dependencies: DatabaseBridge.upsertProject.
    @discardableResult
    package func createOrUpdateProject(id: String, name: String, path: String,
                                       gitRemote: String? = nil, gitBranch: String? = nil) -> Bool {
        guard db.upsertProject(id: id, name: name, path: path, gitRemote: gitRemote, gitBranch: gitBranch) else {
            shellActionNoticeTone = .error
            shellActionNotice = L.t("Could not save the project. Try again.")
            return false
        }
        Task { [weak self] in await self?.loadProjectsFromDatabase(preservingTasks: true) }
        return true
    }

    /// Создать новую сессию в БД
    @MainActor
    /// - Input: `id` — String, `projectId` — String, `title` — String, `directory` — String, `branch` — String?
    /// - Output: нет
    /// - What: Создать новую сессию в БД
    /// - Dependencies: `ProjectSessionRoutingLogic.path`, `ProjectSessionRoutingLogic`, `WorkspacePath`, `AppLog.append`, `Cannot`
    package func createSessionInDatabase(
        id: String,
        projectId: String,
        title: String,
        directory: String,
        branch: String? = nil
    ) {
        guard let projectPath = ProjectSessionRoutingLogic.path(
            projectID: projectId,
            selectedPath: selectedWorkspace?.path,
            workspaces: workspaces.map { ProjectSessionRoutingLogic.WorkspacePath(id: $0.id, path: $0.path) }
        ) else {
           AppLog.append("❌ Cannot create session without a resolvable project: \(projectId)")
            return
        }
        db.createSession(
            id: id,
            projectId: projectPath,
            title: title,
            directory: directory,
            branch: branch,
            agentMode: agentMode.rawValue,
            modelId: selectedModel.isEmpty ? nil : selectedModel,
            providerId: selectedProviderID.isEmpty ? nil : selectedProviderID
        )
        
        // Reload sessions
        Task {
            await loadSessionsFromDatabase(projectId: projectId)
        }
    }
    
    /// Архивировать сессию
    @MainActor
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Архивировать сессию
    /// - Dependencies: нет
    package func archiveSessionInDatabase(id: String) {
        guard db.archiveSession(id: id) else { return }
        removeSessionFromInMemoryState(id: id)
    }
    
    /// Toggle pin статус проекта
    @MainActor
    /// - Input: `projectId` — String
    /// - Output: нет
    /// - What: Toggle pin статус проекта
    /// - Dependencies: нет
    package func toggleProjectPin(projectId: String) {
        db.toggleProjectPin(id: projectId)
        
        // Reload projects
        Task {
            await loadProjectsFromDatabase()
        }
    }
    
    /// Получить API key провайдера из UserDefaults
    /// - Input: `providerId` — String
    /// - Output: String?
    /// - What: Получить API key провайдера из UserDefaults
    /// - Dependencies: нет
    package func getProviderAPIKey(providerId: String) -> String? {
        return db.getProviderAPIKey(providerId: providerId)
    }
    
    /// Сохранить новый API key провайдера
    @MainActor
    /// - Input: `providerId` — String, `apiKey` — String
    /// - Output: нет
    /// - What: Сохранить новый API key провайдера
    /// - Dependencies: нет
    package func saveProviderAPIKey(providerId: String, apiKey: String) {
        db.saveProviderAPIKey(providerId: providerId, apiKey: apiKey)
        
        // Note: CustomProvider.apiKey is non-optional String, so we can't set it to nil
        // The key is now safely stored in UserDefaults and can be retrieved via getSecureAPIKey()
    }
    
    /// Удалить API key провайдера
    @MainActor
    /// - Input: `providerId` — String
    /// - Output: нет
    /// - What: Удалить API key провайдера
    /// - Dependencies: нет
    package func deleteProviderAPIKey(providerId: String) {
        db.deleteProviderAPIKey(providerId: providerId)
    }
    
    /// Поиск сообщений через FTS5
    /// - Input: `query` — String
    /// - Output: [String]
    /// - What: Поиск сообщений через FTS5
    /// - Dependencies: нет
    package func searchMessagesInDatabase(query: String) -> [String] {
        return db.searchMessages(query: query)
    }
    
    // MARK: - Storage Management
    
    @MainActor
    /// - Input: optional override for the program database; otherwise use this AppState's bridge.
    /// - Output: [UsageDataPoint]
    /// - What: combines program usage with project usage from this window's project database home.
    /// - Dependencies: `DatabaseBridge.openProjectDatabase`, `UsageDataSourcesLogic.merge`.
    package func loadUsageDataPoints(database: DatabaseManager? = nil) -> [UsageDataPoint] {
        let legacy = (try? (database ?? databaseBridge.db).usageDataPoints()) ?? []
        let projectPoints = projectPathsForMaintenance.map { path in
            (try? databaseBridge.openProjectDatabase(for: path).usageDataPoints()) ?? [] // best-effort: unavailable projects contribute no usage rows.
        }
        return UsageDataSourcesLogic.merge(legacy: legacy, projects: projectPoints)
    }

}

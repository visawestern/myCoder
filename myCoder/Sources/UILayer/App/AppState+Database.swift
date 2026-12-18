// DatabaseManager integration extension for AppState
import Foundation
import AppKit
import UniformTypeIdentifiers

extension AppState {
    
    /// Получить доступ к DatabaseBridge
    package var db: DatabaseBridge {
        databaseBridge
    }
    
    /// Инициализация базы данных
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Инициализация базы данных
    /// - Dependencies: `MyCoderAPIServer.appendLog`, `ProjectRegistryStore.importLegacyJSON`, `AppTerminationLogic.launchPauseReason`, `GoalStore.pauseActiveGoalsForLaunch`, `GoalService.notifyChanged`, `AppLog.append`
    package func initializeDatabase() async {
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: start")
        // 0. Projects live in the database. A legacy `projects.json` from an
        //    older build is imported once (only into an empty `projects`
        //    table) and archived, so no side registry survives.
        ProjectRegistryStore.importLegacyJSON(homeDirectory: registryHomeDirectory)
        // 1. Выполнить maintenance + авто-архивация
        databaseBridge.db.performMaintenanceIfNeeded()
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: maintenance kicked off")
        // Активные цели после перезапуска никем не выполняются: честно
        // ставим их на паузу с причиной, иначе UI врёт «Выполняется»
        // (owner report 2026-12-07).
        let launchReason = AppTerminationLogic.launchPauseReason(language: appLanguage)
        let pausedAtLaunch = GoalStore.pauseActiveGoalsForLaunch(
            homeDirectory: registryHomeDirectory, reason: launchReason)
        if pausedAtLaunch > 0 {
            GoalService.notifyChanged()
            MyCoderAPIServer.appendLog(
                "🧭 goals paused at launch: \(pausedAtLaunch)")
        }

        // 2. Загрузить проекты из БД
        await loadProjectsFromDatabase()
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: projects loaded")

        // 3. Загрузить стандалон-чаты (аудит 2026-09-08: раньше пропадали)
        loadStandaloneSessionsIntoState()
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: standalone merged, sessions=\(sessions.count)")

        // 4. Восстановить последний проект (user directive 2026-09-08) —
        //    селекция тянет за собой загрузку его сессий, а сайдбар
        //    раскрывает группу выбранного проекта автоматически.
        restoreLastWorkspace()
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: workspace restored")

        // 5. Если есть выбранный проект, загрузить его сессии
        if let currentProjectId = selectedWorkspace?.id {
            await loadSessionsFromDatabase(projectId: currentProjectId)
        }
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: done, sessions=\(sessions.count)")

       AppLog.append("✅ Database initialized successfully")
    }
    
    /// Загрузить проекты из локальной БД
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Загрузить проекты из локальной БД
    /// - Dependencies: `Workspace`, `AppLog.append`, `Loaded`
    package func loadProjectsFromDatabase() async {
        let projects = db.loadProjects()
        
        // Convert to Workspace format (tasks will be populated from sessions)
        let workspacesList = projects.map { project in
            Workspace(
                id: project.id,
                name: project.name,
                path: project.path,
                branch: project.branch,
                tasks: [] // Will be populated from sessions
            )
        }
        
        self.workspaces = workspacesList
        self.refreshProjectRegistry()
        
       AppLog.append("✅ Loaded \(projects.count) projects from database")
    }
    
    /// Загрузить сессии проекта из БД
    @MainActor
    /// - Input: `projectId` — String
    /// - Output: нет
    /// - What: Загрузить сессии проекта из БД
    /// - Dependencies: `ChatSession.standaloneProjectKey`, `WorkspaceSelectionLogic.shouldApplyLoadedSessions`, `WorkspaceTask`
    package func loadSessionsFromDatabase(projectId: String) async {
        // The synthetic "Chats" group (and any unknown id) has no project
        // database: fall back to the standalone rows instead of leaving a
        // wiped list behind. Belt and suspenders with the selectWorkspace
        // early-merge above — whichever path runs, chats stay visible.
        guard projectId != ChatSession.standaloneProjectKey else {
            self.sessions = db.loadStandaloneSessions()
            self.updateSidebarProjectlessSessions(self.sessions)
            return
        }
        guard let targetWorkspace = workspaces.first(where: { $0.id == projectId || $0.path == projectId }) else {
            self.sessions = db.loadStandaloneSessions()
            self.updateSidebarProjectlessSessions(self.sessions)
            return
        }
        let projectPath = targetWorkspace.path
        let loadedSessions = db.loadSessions(projectId: projectPath)

        // A project switch can happen while another load is in flight. Never
        // let the old project's rows overwrite the newly selected project's UI.
        guard WorkspaceSelectionLogic.shouldApplyLoadedSessions(
            selectedID: selectedWorkspace?.id,
            loadedID: targetWorkspace.id
        ) else {
            return
        }

        // Audit 2026-09-09: this used to REPLACE the whole list, wiping the
        // standalone (workspace-less) chats loaded at init — after every
        // restart with a workspace selected, standalone chats vanished from
        // the sidebar ("chat without a project doesn't save"). Merge: project
        // rows win, standalone rows persist. Standalone comes from the
        // DATABASE (not just memory — selectWorkspace clears the list before
        // this load runs, so an in-memory-only union would still wipe).
        let storedStandalone = db.loadStandaloneSessions()
        let standalone = storedStandalone.filter { stored in
            !loadedSessions.contains(where: { loaded in loaded.id == stored.id })
        }
        self.sessions = loadedSessions + standalone
        // Keep the sidebar tree cache in sync: the selected project's chats
        // are already loaded, and the project-less chats live in the global
        // store (F71).
        self.updateSidebarSessions(projectID: targetWorkspace.id, sessions: loadedSessions)
        self.updateSidebarProjectlessSessions(standalone)

        // Convert sessions to workspace tasks
        if let index = workspaces.firstIndex(where: { $0.id == targetWorkspace.id }) {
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
    
    /// Создать новый проект/workspace в БД
    @MainActor
    /// - Input: `id` — String, `name` — String, `path` — String, `gitRemote` — String?, `gitBranch` — String?
    /// - Output: нет
    /// - What: Создать новый проект/workspace в БД
    /// - Dependencies: нет
    package func createOrUpdateProject(id: String, name: String, path: String, gitRemote: String? = nil, gitBranch: String? = nil) {
        db.upsertProject(
            id: id,
            name: name,
            path: path,
            gitRemote: gitRemote,
            gitBranch: gitBranch
        )
        
        // Reload projects
        Task {
            await loadProjectsFromDatabase()
        }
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
    
    /// Получить статистику хранилища
    @MainActor
    /// Real usage data points from the DB for statistics (plan Раздел 10).
    /// `database` инъецируем для тестов: стандартный singletong читает реальную
    /// БД, куда в полном прогоне параллельно пишут другие suite'ы.
    /// - Input: `database` — DatabaseManager
    /// - Output: [UsageDataPoint]
    /// - What: Получить статистику хранилища Real usage data points from the DB for statistics (plan Раздел 10). `database` инъецируем для тестов: стандартный singletong читает реальную БД, куда в полном прогоне параллельно пишут другие suite'ы.
    /// - Dependencies: `DatabaseManager`, `UsageDataPoint`, `ProjectDatabaseManager.manager`, `UsageDataSourcesLogic.merge`
    package func loadUsageDataPoints(database: DatabaseManager = .shared) -> [UsageDataPoint] {
        let legacy = (try? database.usageDataPoints()) ?? []
        let projectPoints = projectPathsForMaintenance.map { path in
            (try? ProjectDatabaseManager.manager(forProjectPath: path).usageDataPoints()) ?? []
        }
        return UsageDataSourcesLogic.merge(legacy: legacy, projects: projectPoints)
    }

}

// MARK: - Models

package struct StorageStats {
    package let databaseSize: UInt64
    package let snapshotSize: UInt64
    package let messageCount: Int
    package let sessionCountsByProject: [(projectId: String, active: Int, archived: Int)]
    
    package var databaseSizeFormatted: String {
        ByteCountFormatter.string(fromByteCount: Int64(databaseSize), countStyle: .file)
    }
    
    package var snapshotSizeFormatted: String {
        ByteCountFormatter.string(fromByteCount: Int64(snapshotSize), countStyle: .file)
    }
    
    package var totalSizeFormatted: String {
        ByteCountFormatter.string(fromByteCount: Int64(databaseSize + snapshotSize), countStyle: .file)
    }
    
    package var totalActiveSessions: Int {
        sessionCountsByProject.reduce(0) { $0 + $1.active }
    }
    
    package var totalArchivedSessions: Int {
        sessionCountsByProject.reduce(0) { $0 + $1.archived }
    }
}


import Foundation
import AppKit
import UniformTypeIdentifiers

extension AppState {
    /// - Input: что делаем и сама операция.
    /// - Output: нет.
    /// - What: best-effort обслуживание хранилища: ошибка идёт в лог, а не
    ///   исчезает (книга 5.1).
    /// - Dependencies: `AppLog`.
    func bestEffortStorage(_ what: String, _ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            AppLog.append("⚠️ storage maintenance \(what) failed: \(error)")
        }
    }

    /// - Parameter homeDirectory: DI-шов для тестов (изолированная БД). Прод
    ///   использует дефолтный реальный home — поведение не меняется.
    /// - Input: `homeDirectory` — URL
    /// - Output: StorageStats
    /// - What: - Parameter homeDirectory: DI-шов для тестов (изолированная БД). Прод использует дефолтный реальный home — поведение не меняется.
    /// - Dependencies: `FileManager.default`, `StorageStats`, `ProjectStorageStatsLogic`, `Snapshot`, `ProjectStorageStatsLogic.globalIdentifier`, `ProjectDatabaseManager.manager`
    package func loadStorageStats(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> StorageStats {
        let globalCounts = (try? databaseBridge.db.sessionCountsByProject()) ?? []
        let globalSnapshot = ProjectStorageStatsLogic.Snapshot(
            databaseSize: databaseBridge.db.databaseFileSize(),
            messageCount: (try? databaseBridge.db.messageCount()) ?? 0,
            active: globalCounts.reduce(0) { $0 + $1.active },
            archived: globalCounts.reduce(0) { $0 + $1.archived },
            projectID: ProjectStorageStatsLogic.globalIdentifier
        )
        let projectSnapshots = projectPathsForMaintenance.compactMap { path -> ProjectStorageStatsLogic.Snapshot? in
            guard let projectDB = try? ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: homeDirectory),
                  let sessions = try? projectDB.getAllSessions(includeArchived: true) else {
                return nil
            }
            return ProjectStorageStatsLogic.Snapshot(
                databaseSize: projectDB.databaseFileSizeBytes(),
                messageCount: (try? projectDB.messageCount()) ?? 0,
                active: sessions.filter { !$0.isArchived }.count,
                archived: sessions.filter(\.isArchived).count,
                projectID: path
            )
        }
        let aggregate = ProjectStorageStatsLogic.aggregate(
            global: globalSnapshot,
            projects: projectSnapshots,
            snapshotSize: FileSnapshotManager.shared.snapshotsSizeBytes()
        )
        return StorageStats(
            databaseSize: aggregate.databaseSize,
            snapshotSize: aggregate.snapshotSize,
            messageCount: aggregate.messageCount,
            sessionCountsByProject: aggregate.sessionCounts.map {
                (projectId: $0.projectID, active: $0.active, archived: $0.archived)
            }
        )
    }
    
    package var projectPathsForMaintenance: [String] {
        var paths = Set(workspaces.map { ChatSession.normalizedPath($0.path) })
        if let selectedPath = selectedWorkspace?.path {
            paths.insert(ChatSession.normalizedPath(selectedPath))
        }
        return paths.sorted()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: на main actor перезагружает проекты и сессии выбранного проекта, чистит удалённые вкладки.
    /// - Dependencies: `loadProjectsFromDatabase`, `loadSessionsFromDatabase`, `pruneDeletedChatTabs`, `pruneRecentlyClosedTabs`.
    private func refreshProjectSessionUI() {
        Task { @MainActor in
            await loadProjectsFromDatabase()
            if let projectID = selectedWorkspace?.id {
                await loadSessionsFromDatabase(projectId: projectID)
            }
            // Чаты, удалённые пачкой, не оставляют висящих вкладок.
            pruneDeletedChatTabs()
            pruneRecentlyClosedTabs()
        }
    }

    /// Archive sessions older than N days in the legacy store and every loaded
    /// project database. The legacy pass preserves history created before the
    /// per-project storage migration; project DBs are the canonical path now.
    /// - Input: `days` — Int, `homeDirectory` — URL
    /// - Output: нет
    /// - What: Archive sessions older than N days in the legacy store and every loaded project database. The legacy pass preserves history created before the per-project storage migration; project DBs are the canonical path now.
    /// - Dependencies: `FileManager.default`, `StorageAuditLog.append`, `ProjectDatabaseManager.manager`
    package func archiveOldSessions(days: Int,
                            homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        try? StorageAuditLog.append(action: "sessions.archive_old",
                                    detail: "days=\(days)",
                                    homeDirectory: homeDirectory)
        _ = try? databaseBridge.db.archiveSessionsOlderThan(days: days)
        for path in projectPathsForMaintenance {
            guard let projectDB = try? ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: homeDirectory) else { continue }
            _ = try? projectDB.archiveSessionsOlderThan(days: days)
        }
        refreshProjectSessionUI()
    }

    /// Permanently delete archived sessions from the legacy store and every
    /// loaded project database.
    /// - Input: `homeDirectory` — URL
    /// - Output: Int
    /// - What: Permanently delete archived sessions from the legacy store and every loaded project database.
    /// - Dependencies: `FileManager.default`, `StorageAuditLog.append`, `ProjectDatabaseManager.manager`
    package func deleteArchivedSessions(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int {
        try? StorageAuditLog.append(action: "sessions.delete_archived",
                                    detail: "all",
                                    homeDirectory: homeDirectory)
        var count = (try? databaseBridge.db.deleteArchivedSessions()) ?? 0
        for path in projectPathsForMaintenance {
            guard let projectDB = try? ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: homeDirectory) else { continue }
            let deleted = (try? projectDB.deleteArchivedSessions()) ?? 0
            count += deleted
            if deleted > 0 { bestEffortStorage("project vacuum") { try projectDB.vacuum() } }
        }
        if count > 0 { bestEffortStorage("vacuum") { try databaseBridge.db.vacuum() } }
        if count > 0 { refreshProjectSessionUI() }
        return count
    }

    /// Permanently delete sessions older than N days from the legacy store and
    /// every loaded project database.
    /// - Input: `days` — Int, `homeDirectory` — URL
    /// - Output: Int
    /// - What: Permanently delete sessions older than N days from the legacy store and every loaded project database.
    /// - Dependencies: `FileManager.default`, `StorageAuditLog.append`, `ProjectDatabaseManager.manager`
    package func deleteSessionsOlderThan(days: Int,
                                 homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int {
        try? StorageAuditLog.append(action: "sessions.delete_older",
                                    detail: "days=\(days)",
                                    homeDirectory: homeDirectory)
        var count = (try? databaseBridge.db.deleteSessionsOlderThan(days: days)) ?? 0
        for path in projectPathsForMaintenance {
            guard let projectDB = try? ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: homeDirectory) else { continue }
            let deleted = (try? projectDB.deleteSessionsOlderThan(days: days)) ?? 0
            count += deleted
            if deleted > 0 { bestEffortStorage("project vacuum") { try projectDB.vacuum() } }
        }
        if count > 0 { bestEffortStorage("vacuum") { try databaseBridge.db.vacuum() } }
        if count > 0 { refreshProjectSessionUI() }
        return count
    }

    /// Clears in-memory selection/navigation/sessions/projects (no DB I/O).
    /// Round 10 — the crash fix is verifiable without touching the real
    /// database, so tests never race on ~/.mycoder/mycoder.db.
    /// Also clears the sidebar chat caches: after a full database reset they
    /// would otherwise keep showing the old chats (bug report 2026-10-30).
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Clears in-memory selection/navigation/sessions/projects (no DB I/O). Round 10 — the crash fix is verifiable without touching the real database, so tests never race on ~/.mycoder/mycoder.db. Also clears the sidebar chat caches: after a full database reset they would otherwise keep showing the old chats (bug report 2026-10-30).
    /// - Dependencies: `ChatTabStripLogic.defaultsKey`, `ChatTabStripLogic.recentlyClosedDefaultsKey`
    package func clearInMemoryState() {
        selectedSession = nil
        selectedWorkspace = nil
        sessions = []
        projects = []
        // Директива владельца 2026-12-13: при полной очистке баз активные
        // вкладки открытых чатов сверху должны обнуляться вместе с их
        // персистентным ключом — иначе мёртвые вкладки воскресают при запуске.
        openChatTabs = []
        recentlyClosedChatTabs = []
        defaults.removeObject(forKey: ChatTabStripLogic.defaultsKey)
        defaults.removeObject(forKey: ChatTabStripLogic.recentlyClosedDefaultsKey)
        clearSidebarSessionCaches()
        clearNavigationHistory()
    }

    /// Reset storage by explicit scope (plan Раздел 8 Блок 1 п.10).
    /// Honest, predictable behavior: deletes exactly the planned paths and
    /// clears selection/navigation.
    ///
    /// Round 14 (test-safety): `homeDirectory` is injectable so tests sandbox
    /// the reset to a temp dir instead of the REAL user home (the old
    /// StorageResetCrashTests deleted the real ~/.mycoder/mycoder.db).
    /// `resetDatabase` is a closure so tests can substitute a no-op and never
    /// touch `databaseBridge.db`.
    @MainActor
    /// - Input: `scope` — StorageResetScope, `homeDirectory` — URL, `projectPaths` — [String], `resetDatabase` — (() -> Void)?
    /// - Output: нет
    /// - What: Reset storage by explicit scope (plan Раздел 8 Блок 1 п.10). Honest, predictable behavior: deletes exactly the planned paths and clears selection/navigation.
    /// - Dependencies: `StorageResetScope`, `FileManager.default`, `StorageResetLogic.plan`, `StorageAuditLog.append`, `ProjectDatabaseManager.evictAll`
    package func resetStorage(scope: StorageResetScope,
                      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                      projectPaths: [String] = [],
                      resetDatabase: (() -> Void)? = nil) {
        let home = homeDirectory
        let plan = StorageResetLogic.plan(
            for: scope,
            homeDirectory: home,
            projectPaths: projectPaths
        )

        // Audit the reset (plan Раздел 8 п.46) BEFORE the deletion so the log
        // survives any crash mid-reset.
        try? StorageAuditLog.append(action: "storage.reset",
                                    detail: "scope=\(plan.scope) paths=\(plan.deletesPaths.joined(separator: ", "))",
                                    homeDirectory: home)

        if scope == .fullDatabase {
            // Drop every pooled project connection before its file disappears,
            // otherwise a stale inode could keep serving deleted data.
            ProjectDatabaseManager.evictAll()
        }

        // Delete exactly the planned paths and their SQLite sidecars
        // (-journal/-wal/-shm). The live connection is still open for this
        // brief instant; the default `resetDatabase` closure immediately closes
        // it (wipeAndReopen) so the deleted inode can never poison later
        // statements, and `SQLiteSafeQuery` makes any transient error during
        // the window throw instead of crash (SIGILL).
        for path in plan.deletesPaths {
            try? FileManager.default.removeItem(atPath: path)
            for suffix in ["-journal", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }

        // Reinitialize the app database (recreates the cleared mycoder.db on
        // disk). Default = wipeAndReopen(): closes the stale open handle to
        // the removed file, ensures the file+sidecars are gone, and opens a
        // brand-new empty database. Tests substitute a no-op closure so the
        // real singleton is never touched.
        if let resetDatabase {
            resetDatabase()
        } else {
            try? databaseBridge.db.wipeAndReopen()
        }

        clearInMemoryState()

        Task { @MainActor in
            await loadProjectsFromDatabase()
        }
    }

}

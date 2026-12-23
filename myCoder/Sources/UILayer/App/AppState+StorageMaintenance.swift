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

    /// - Input: optional project and legacy snapshot home for an explicit read.
    /// - Output: storage statistics for this window's sources.
    /// - What: uses the owning bridge for the program database and, by default, its project home.
    /// - Dependencies: DatabaseBridge, ProjectStorageStatsLogic, FileSnapshotManager.
    package func loadStorageStats(homeDirectory: URL? = nil) -> StorageStats {
        let projectHome = homeDirectory ?? databaseBridge.projectHomeDirectory
        var databaseURLs = [databaseBridge.db.persistentDatabaseURL].compactMap { $0 }
        let globalCounts = (try? databaseBridge.db.sessionCountsByProject()) ?? []
        let globalSnapshot = ProjectStorageStatsLogic.Snapshot(
            databaseSize: 0,
            messageCount: (try? databaseBridge.db.messageCount()) ?? 0,
            active: globalCounts.reduce(0) { $0 + $1.active },
            archived: globalCounts.reduce(0) { $0 + $1.archived },
            projectID: ProjectStorageStatsLogic.globalIdentifier
        )
        let projectSnapshots = projectPathsForMaintenance.compactMap { path -> ProjectStorageStatsLogic.Snapshot? in
            guard let projectDB = try? ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: projectHome), // best-effort: a removed or unavailable project is omitted from the count.
                  let sessions = try? projectDB.getAllSessions(includeArchived: true) else {
                return nil
            }
            databaseURLs.append(projectDB.databaseFileURL)
            return ProjectStorageStatsLogic.Snapshot(
                databaseSize: 0,
                messageCount: (try? projectDB.messageCount()) ?? 0,
                active: sessions.filter { !$0.isArchived }.count,
                archived: sessions.filter(\.isArchived).count,
                projectID: path
            )
        }
        // Opening a missing project namespace can grow the shared WAL.
        // Measure each physical file only after all namespace opens above.
        var files = StorageDatabaseFileSet()
        let databaseSize = databaseURLs.reduce(into: UInt64(0)) { size, url in
            size += files.uncountedBytes(for: url)
        }
        let aggregate = ProjectStorageStatsLogic.aggregate(
            global: globalSnapshot,
            projects: projectSnapshots,
            snapshotSize: FileSnapshotManager.snapshotsSizeBytes(homeDirectory: projectHome)
        )
        return StorageStats(
            databaseSize: databaseSize,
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

    /// - Input: project storage home.
    /// - Output: actual committed chat count and any failed storage sections.
    /// - What: deletes chats that remain archived, with one transaction per section.
    /// - Dependencies: deleteChats, DatabaseManager, ProjectDatabaseManager.
    package func deleteArchivedSessions(
        homeDirectory: URL? = nil
    ) -> BulkChatDeletionSummary {
        deleteChats(action: "sessions.delete_archived", detail: "all", homeDirectory: homeDirectory,
                    fromApp: { try $0.deleteArchivedSessions() },
                    fromProject: { try $0.deleteArchivedSessions() })
    }

    /// - Input: age in days and project storage home.
    /// - Output: actual committed chat count and any failed storage sections.
    /// - What: deletes chats that still meet the existing age condition.
    /// - Dependencies: deleteChats, DatabaseManager, ProjectDatabaseManager.
    package func deleteSessionsOlderThan(
        days: Int, homeDirectory: URL? = nil
    ) -> BulkChatDeletionSummary {
        deleteChats(action: "sessions.delete_older", detail: "days=\(days)", homeDirectory: homeDirectory,
                    fromApp: { try $0.deleteSessionsOlderThan(days: days) },
                    fromProject: { try $0.deleteSessionsOlderThan(days: days) })
    }

    /// - Input: audit metadata, the existing project home and one operation per storage section.
    /// - Output: committed counts and failed sections, without claiming a cross-section rollback.
    /// - What: keeps the prior scope and refreshes only for committed deletions.
    /// - Dependencies: BulkChatDeletionSummary, ProjectDatabaseManager, compactDatabaseFiles.
    private func deleteChats(
        action: String, detail: String, homeDirectory: URL?,
        fromApp: (DatabaseManager) throws -> Int, fromProject: (ProjectDatabaseManager) throws -> Int
    ) -> BulkChatDeletionSummary {
        let projectHome = homeDirectory ?? databaseBridge.projectHomeDirectory
        bestEffortStorage("record chat cleanup") {
            try StorageAuditLog.append(action: action, detail: detail, homeDirectory: projectHome)
        }
        var summary = BulkChatDeletionSummary()
        summary.attempt { try fromApp(databaseBridge.db) }
        var changedProjects: [ProjectDatabaseManager] = []
        for path in projectPathsForMaintenance {
            summary.attempt {
                let projectDB = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: projectHome)
                let deleted = try fromProject(projectDB)
                if deleted > 0 { changedProjects.append(projectDB) }
                return deleted
            }
        }
        if summary.committedChats > 0 {
            compactDatabaseFiles(projects: changedProjects)
            refreshProjectSessionUI()
        }
        return summary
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
    /// - Dependencies: windowPersistence.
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
        defaults.removeObject(forKey: windowPersistence.key(.openChatTabs))
        defaults.removeObject(forKey: windowPersistence.key(.recentlyClosedChatTabs))
        clearSidebarSessionCaches()
        clearNavigationHistory()
    }

    /// Reset storage by explicit scope (plan Раздел 8 Блок 1 п.10).
    /// Cache clearing leaves persistent storage and navigation untouched.
    /// Only the full reset deletes the planned paths and clears navigation.
    ///
    /// Round 14 (test-safety): `homeDirectory` is injectable so tests sandbox
    /// the reset to a temp dir instead of the REAL user home (the old
    /// StorageResetCrashTests deleted the real ~/.mycoder/mycoder.db).
    /// `resetDatabase` is a closure so tests can substitute a no-op and never
    /// touch `databaseBridge.db`.
    @MainActor
    /// - Input: reset scope and its workspace, optional injected database and cache actions.
    /// - Output: нет
    /// - What: separate the in-memory cache action from the existing full database reset.
    /// - Dependencies: `StorageResetScope`, `FileManager.default`, `StorageResetLogic.plan`, `StorageAuditLog.append`, `ProjectDatabaseManager.evictAll`
    package func resetStorage(scope: StorageResetScope,
                      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                      projectPaths: [String] = [],
                      resetDatabase: (() -> Void)? = nil,
                      clearCache: (() throws -> Void)? = nil) {
        if scope == .appCacheOnly {
            clearChatRenderingCache(using: clearCache)
            return
        }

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
        let observation = StorageResetLogic.executeObservingFailures(
            plan,
            databasePath: MyCoderPaths.globalDatabaseURL(homeDirectory: home).path,
            retryDatabasePath: resetDatabase == nil ? databaseBridge.db.dbPath : nil,
            remove: { try FileManager.default.removeItem(atPath: $0) },
            reopen: { retries in
                if let resetDatabase {
                    resetDatabase()
                } else {
                    try databaseBridge.db.wipeAndReopen(observing: &retries)
                }
            }
        )

        clearInMemoryState()
        presentation.storageResetObservation = presentation.storageResetObservation.applying(observation, for: scope)

        Task { @MainActor in
            await loadProjectsFromDatabase()
        }
    }

    /// - Input: an optional cache operation for an isolated test.
    /// - Output: none; only the storage panel's failure observation is updated.
    /// - What: discards generation-safe Markdown render/height and code highlight caches.
    /// - Dependencies: MarkdownAttributedStringBuilder, CodeSyntaxHighlighter, AppLog.
    @MainActor
    private func clearChatRenderingCache(using clearCache: (() throws -> Void)?) {
        let completed: Void? = AppLog.attempt("Clear chat rendering cache") {
            if let clearCache {
                try clearCache()
            } else {
                MarkdownAttributedStringBuilder.clearCaches()
                CodeSyntaxHighlighter.resetHighlightCache()
            }
        }
        let observation = presentation.storageResetObservation.recordingCacheClearFailure(completed == nil)
        if presentation.storageResetObservation != observation {
            presentation.storageResetObservation = observation
        }
    }

}

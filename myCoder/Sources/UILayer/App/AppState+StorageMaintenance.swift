import Foundation
import AppKit
import UniformTypeIdentifiers

extension AppState {
    /// - Input: что делаем и сама операция.
    /// - Output: нет.
    /// - What: best-effort обслуживание хранилища: ошибка идёт в лог, а не
    ///   исчезает (книга 5.1).
    /// - Dependencies: `AppLog`.
    private func bestEffortStorage(_ what: String, _ operation: () throws -> Void) {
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

    /// Сбросить базу данных
    /// - Input: нет
    /// - Output: нет
    /// - What: Сбросить базу данных
    /// - Dependencies: нет
    package func resetDatabase() {
        bestEffortStorage("reset") { try databaseBridge.db.reset() }
        Task { @MainActor in
            await loadProjectsFromDatabase()
            sessions = []
        }
    }
    
    /// Сжать legacy and every project-scoped database (VACUUM).
    /// - Input: нет
    /// - Output: нет
    /// - What: Сжать legacy and every project-scoped database (VACUUM).
    /// - Dependencies: `ProjectDatabaseManager.manager`
    package func vacuumDatabase() {
        bestEffortStorage("vacuum") { try databaseBridge.db.vacuum() }
        for path in projectPathsForMaintenance {
            guard let projectDB = try? ProjectDatabaseManager.manager(forProjectPath: path) else { continue }
            bestEffortStorage("project vacuum") { try projectDB.vacuum() }
        }
    }

    /// Сжать per-project БД конкретного проекта (plan Раздел 8 п.28).
    /// Автобэкап перед VACUUM (plan Раздел 8 п.49) — на случай повреждения
    /// при сжатии остаётся рабочая копия.
    /// - Input: `path` — String, `homeDirectory` — URL
    /// - Output: Bool
    /// - What: Сжать per-project БД конкретного проекта (plan Раздел 8 п.28). Автобэкап перед VACUUM (plan Раздел 8 п.49) — на случай повреждения при сжатии остаётся рабочая копия.
    /// - Dependencies: `FileManager.default`, `ProjectAutoBackupLogic.createBackup`, `ProjectAutoBackupLogic.prune`, `ProjectDatabaseManager.manager`
    package func vacuumProject(
        path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        bestEffortStorage("backup before vacuum") {
            _ = try ProjectAutoBackupLogic.createBackup(projectPath: path, homeDirectory: homeDirectory)
        }
        bestEffortStorage("backup prune before vacuum") {
            try ProjectAutoBackupLogic.prune(projectPath: path, homeDirectory: homeDirectory)
        }
        guard let db = try? ProjectDatabaseManager.manager(
            forProjectPath: path, homeDirectory: homeDirectory
        ) else { return false }
        do {
            try db.vacuum()
            return true
        } catch {
            return false
        }
    }

    /// Export the current project's full history via ProjectHistoryExporter.
    /// This wires the exporter into live code so it is no longer an orphan
    /// (Round 7 orphan-wiring requirement).
    /// - Input: нет
    /// - Output: Data?
    /// - What: Export the current project's full history via ProjectHistoryExporter. This wires the exporter into live code so it is no longer an orphan (Round 7 orphan-wiring requirement).
    /// - Dependencies: `ProjectDatabaseManager.manager`, `ProjectHistoryExporter.export`
    package func exportProjectHistory() -> Data? {
        guard let path = selectedWorkspace?.path,
              let db = try? ProjectDatabaseManager.manager(forProjectPath: path) else { return nil }
        return try? ProjectHistoryExporter.export(from: db)
    }

    /// Import a previously exported project history bundle.
    @discardableResult
    /// - Input: `data` — Data
    /// - Output: ProjectHistoryExporter.ImportSummary?
    /// - What: Import a previously exported project history bundle.
    /// - Dependencies: `ProjectHistoryExporter`, `ImportSummary`, `ProjectDatabaseManager.manager`, `ProjectHistoryExporter.importBundle`
    package func importProjectHistory(_ data: Data) -> ProjectHistoryExporter.ImportSummary? {
        guard let path = selectedWorkspace?.path,
              let db = try? ProjectDatabaseManager.manager(forProjectPath: path) else { return nil }
        return try? ProjectHistoryExporter.importBundle(data, into: db)
    }
    
    /// Архивировать сессию и обновить UI
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Архивировать сессию и обновить UI
    /// - Dependencies: нет
    package func archiveSessionInDatabaseUI(id: String) {
        db.archiveSession(id: id)
        // Архивный чат уходит из сайдбара — и из вкладок тоже.
        dropChatTab(id: id)
        if let projectId = selectedWorkspace?.id {
            Task { @MainActor in
                await loadSessionsFromDatabase(projectId: projectId)
            }
        }
    }
    
    /// Разархивировать сессию
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Разархивировать сессию
    /// - Dependencies: нет
    package func unarchiveSessionInDatabase(id: String) {
        bestEffortStorage("unarchive") { try databaseBridge.db.unarchiveSession(id: id) }
        if let projectId = selectedWorkspace?.id {
            Task { @MainActor in
                await loadSessionsFromDatabase(projectId: projectId)
            }
        }
    }

    // MARK: - Session row actions (rename / share / export / delete)

    /// Rename a chat from the sidebar or a tab's context menu. Updates the
    /// owning store first and every in-memory cache only after the DB write
    /// succeeds, so the UI can never show a title that was not persisted.
    @MainActor
    /// - Input: `id` — String, `title` — String
    /// - Output: нет
    /// - What: Rename a chat from the sidebar or a tab's context menu. Updates the owning store first and every in-memory cache only after the DB write succeeds, so the UI can never show a title that was not persisted.
    /// - Dependencies: `Could`, `SidebarSessionRenameLogic.renaming`
    package func renameSessionInDatabaseUI(id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard db.renameSession(id: id, title: trimmed) else {
            shellActionNotice = "Could not rename the chat — it is no longer in the database."
            shellActionNoticeTone = .error
            return
        }
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index].title = trimmed
        }
        if selectedSession?.id == id {
            selectedSession?.title = trimmed
        }
        // Заголовок виден и вне текущего проекта: сайдбар держит свои кэши,
        // а вкладки в строке заголовка — свои копии заголовка.
        sidebarProjectSessions = SidebarSessionRenameLogic.renaming(
            id: id, title: trimmed, in: sidebarProjectSessions)
        sidebarProjectlessSessions = SidebarSessionRenameLogic.renaming(
            id: id, title: trimmed, in: sidebarProjectlessSessions)
        if let index = openChatTabs.firstIndex(where: { $0.id == id }),
           openChatTabs[index].title != trimmed {
            openChatTabs[index].title = trimmed
            persistChatTabs()
        }
    }

    /// Hard-delete a chat from the sidebar. Dependent rows (messages, parts,
    /// tool calls) are removed explicitly in the DB; the in-memory list is
    /// updated only after a successful delete.
    @MainActor
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Hard-delete a chat from the sidebar. Dependent rows (messages, parts, tool calls) are removed explicitly in the DB; the in-memory list is updated only after a successful delete.
    /// - Dependencies: `ModelRouteJournalStore`, `ModelRoutingStore`, `ProjectTodoStore.dropSessionTable`
    package func deleteSessionInDatabaseUI(id: String) {
        guard db.deleteSession(id: id) else { return }
        // The sidebar tree renders its own caches, so removing the chat from
        // `sessions` alone left a dead row that opened an empty chat.
        removeSessionFromInMemoryState(id: id)
        // M1: the deleted chat's routing evidence and chat-level override must
        // not outlive it — clear both, and drop the panel's journal view if it
        // was showing exactly this chat's nodes.
        ModelRouteJournalStore().clear(sessionID: id)
        ModelRoutingStore().clearChat(sessionID: id)
        // Чеклист чата без проекта живёт в своей таблице `session:<id>`.
        ProjectTodoStore.dropSessionTable(sessionID: id)
        if modelRouteJournal.contains(where: { $0.sessionID == id }) {
            modelRouteJournal = []
        }
    }

    /// Title for a chat that may live outside the currently loaded project:
    /// in-memory list first, then the sidebar caches, then nil.
    /// - Input: `sessionId` — String
    /// - Output: String?
    /// - What: Title for a chat that may live outside the currently loaded project: in-memory list first, then the sidebar caches, then nil.
    /// - Dependencies: нет
    private func transcriptTitle(for sessionId: String) -> String? {
        if let session = sessions.first(where: { $0.id == sessionId }) { return session.title }
        if let session = sidebarKnownSessions.first(where: { $0.id == sessionId }) { return session.title }
        return nil
    }

    /// Full transcript (Markdown) for Share/Export, read from the store that
    /// owns the session. Uses the FULL message load (with tool results), so
    /// exported transcripts contain complete tool outputs.
    ///
    /// Чаты из других проектов, которых нет в памяти, тоже экспортируются:
    /// заголовок берётся из кэшей сайдбара либо из сохранённого заголовка
    /// вкладки (`fallbackTitle`).
    /// - Input: `sessionId` — String, `fallbackTitle` — String?
    /// - Output: String?
    /// - What: Full transcript (Markdown) for Share/Export, read from the store that owns the session. Uses the FULL message load (with tool results), so exported transcripts contain complete tool outputs.
    /// - Dependencies: `SessionTranscriptLogic.markdown`, `Chat`
    package func sessionTranscriptMarkdown(sessionId: String, fallbackTitle: String? = nil) -> String? {
        let knownTitle = transcriptTitle(for: sessionId)
            ?? fallbackTitle
            ?? openChatTabs.first(where: { $0.id == sessionId })?.title
        let messages = databaseBridge.loadMessageTailFull(sessionId: sessionId, take: nil)
        // Чат не найден ни в одном кэше и сообщений нет — экспортировать нечего.
        if knownTitle == nil && messages.isEmpty { return nil }
        return SessionTranscriptLogic.markdown(title: knownTitle ?? "Chat", messages: messages)
    }

    /// Save the transcript through a real save panel. Returns nil when the
    /// user cancels or the write fails.
    @MainActor
    @discardableResult
    /// - Input: `sessionId` — String, `fallbackTitle` — String?
    /// - Output: URL?
    /// - What: Save the transcript through a real save panel. Returns nil when the user cancels or the write fails.
    /// - Dependencies: `Chat`, `NSSavePanel`, `UTType`, `SessionTranscriptLogic.fileName`, `Export`, `SheetModalSupport.panel`
    package func exportSessionTranscript(sessionId: String, fallbackTitle: String? = nil) async -> URL? {
        guard let markdown = sessionTranscriptMarkdown(sessionId: sessionId, fallbackTitle: fallbackTitle) else { return nil }
        let title = transcriptTitle(for: sessionId)
            ?? fallbackTitle
            ?? openChatTabs.first(where: { $0.id == sessionId })?.title
            ?? "Chat"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = SessionTranscriptLogic.fileName(title: title)
        panel.canCreateDirectories = true
        panel.prompt = L.t("Export")
        guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return nil }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            shellActionNotice = "Could not export transcript: \(error.localizedDescription)"
            shellActionNoticeTone = .error
            return nil
        }
    }
}

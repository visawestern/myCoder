import Foundation
import AppKit
import UniformTypeIdentifiers

/// Обслуживание базы: сброс, VACUUM, экспорт и импорт истории, архив чатов.
extension AppState {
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
    
    /// - Input: none.
    /// - Output: none.
    /// - What: compacts each physical database at most once.
    /// - Dependencies: ProjectDatabaseManager.manager, compactDatabaseFiles.
    package func vacuumDatabase() {
        let home = databaseBridge.projectHomeDirectory
        for path in projectPathsForMaintenance {
            // Every namespace for this home is in one file; take the first available handle.
            if let projectDB = try? ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: home) {
                compactDatabaseFiles(projects: [projectDB])
                return
            }
        }
        compactDatabaseFiles(projects: [])
    }

    /// - Input: project handles involved in this action, after any deletes finish.
    /// - Output: none.
    /// - What: attempts VACUUM once per backing file; the app handle goes first.
    /// - Dependencies: StorageDatabaseFileSet and both owners' vacuum methods.
    func compactDatabaseFiles(projects: [ProjectDatabaseManager]) {
        let appDatabase = databaseBridge.db
        var files = StorageDatabaseFileSet()
        if files.claimVacuum(for: appDatabase.persistentDatabaseURL) {
            bestEffortStorage("vacuum") { try appDatabase.vacuum() }
        }
        for project in projects {
            guard files.claimVacuum(for: project.databaseFileURL) else { continue }
            bestEffortStorage("project vacuum") { try project.vacuum() }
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
}

import Foundation
import MyCoderCore

/// Project rows of the program database: load and maintain the registry the
/// sidebar workspaces come from.
extension DatabaseBridge {

    /// Загрузить все проекты из БД
    /// - Input: none
    /// - Output: workspaces
    /// - What: reads all project rows
    /// - Dependencies: DatabaseManager.getAllProjects
    package func loadProjects() -> [Workspace] {
        loadProjectsIfAvailable() ?? []
    }

    /// - Input: the shared project database.
    /// - Output: nil on read failure, an empty array for a genuinely empty catalog.
    /// - What: a window regaining focus can retain its last known project list.
    /// - Dependencies: DatabaseManager.getAllProjects.
    package func loadProjectsIfAvailable() -> [Workspace]? {
        do {
            let records = try db.getAllProjects()
            return records.map { record in
                Workspace(
                    id: record.id,
                    name: record.name,
                    path: record.path,
                    branch: record.gitBranch,
                    tasks: [] // Lazy load: sessions → tasks conversion happens in AppState
                )
            }
        } catch {
           AppLog.append("❌ Failed to load projects: \(error)")
            return nil
        }
    }

    /// Создать или обновить проект в БД
    /// - Input: id, name, path, git fields
    /// - Output: true only when the registry accepted the change.
    /// - What: inserts or updates one project row
    /// - Dependencies: DatabaseManager
    @discardableResult
    package func upsertProject(id: String, name: String, path: String, gitRemote: String? = nil, gitBranch: String? = nil) -> Bool {
        do {
            let existing = try db.getAllProjects().first(where: { $0.id == id })
            if let existing {
                // Update mutable fields on existing records (name, branch, remote)
                // instead of silently ignoring changes.
                try db.updateProject(
                    id: id,
                    name: name,
                    gitRemote: gitRemote ?? existing.gitRemote,
                    gitBranch: gitBranch ?? existing.gitBranch
                )
                try db.updateProjectLastOpened(id: id)
            } else {
                try db.insertProject(
                    id: id,
                    name: name,
                    path: path,
                    gitRemote: gitRemote,
                    gitBranch: gitBranch
                )
            }
            return true
        } catch {
            AppLog.append("❌ Failed to upsert project: \(error)")
            return false
        }
    }

    /// Пометить проект как недавно открытый
    /// - Input: id
    /// - Output: none
    /// - What: updates last-opened
    /// - Dependencies: DatabaseManager.updateProjectLastOpened
    package func markProjectAsOpened(id: String) {
        do {
            try db.updateProjectLastOpened(id: id)
        } catch {
           AppLog.append("❌ Failed to mark project as opened: \(error)")
        }
    }

    /// Toggle pin статус проекта
    /// - Input: id
    /// - Output: none
    /// - What: flips the pin flag
    /// - Dependencies: DatabaseManager.toggleProjectPin
    package func toggleProjectPin(id: String) {
        do {
            try db.toggleProjectPin(id: id)
        } catch {
           AppLog.append("❌ Failed to toggle pin: \(error)")
        }
    }
}

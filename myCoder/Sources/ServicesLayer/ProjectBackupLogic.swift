import Foundation

import MyCoderCore
import MyCoderStorage
/// Project backup (plan Раздел 8 п.29/п.30). Export bundles the project's
/// namespace from the SINGLE global database into one `.zip` archive; import
/// restores it. User files are never touched.
///
/// Директива владельца 2026-12-13: `<project>/.mycoder` больше не существует,
/// поэтому архив содержит только `namespace-backup.db` (таблицы проекта),
/// без копии служебной папки.
package struct ProjectBackupPlan: Equatable {
    package let archiveName: String

    package init(archiveName: String) {
        self.archiveName = archiveName
    }
}

package enum ProjectBackupLogic {

    /// Compute the archive name for a project.
    /// - Input: `projectPath` — String
    /// - Output: ProjectBackupPlan
    /// - What: Compute the archive name for a project.
    /// - Dependencies: `ProjectBackupPlan`
    package static func plan(projectPath: String) -> ProjectBackupPlan {
        let folderName = (projectPath as NSString).lastPathComponent
        return ProjectBackupPlan(archiveName: "\(folderName)-mycoder-backup.zip")
    }

    /// Имя файла namespace в архиве (корень архива).
    package static let namespaceBackupName = "namespace-backup.db"

    /// Export the project's namespace to a .zip at `destination`.
    /// Uses `/usr/bin/ditto -c -k` (macOS built-in, no third-party deps).
    /// `homeDirectory` — дом базы проекта (DI для тестов; прод — реальный home).
    @discardableResult
    /// - Input: `projectPath` — String, `destination` — URL, `homeDirectory` — URL
    /// - Output: Bool
    /// - What: Export the project's namespace to a .zip at `destination`. Uses `/usr/bin/ditto -c -k` (macOS built-in, no third-party deps). `homeDirectory` — дом базы проекта (DI для тестов; прод — реальный home).
    /// - Dependencies: `FileManager.default`, `ProjectDatabaseManager.hasExistingDatabase`, `ProjectDatabaseManager.manager`, `ProjectNamespaceTransfer.export`, `Process`
    package static func export(projectPath: String, to destination: URL,
                       homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard FileManager.default.fileExists(atPath: projectPath),
              ProjectDatabaseManager.hasExistingDatabase(
                projectPath: projectPath, homeDirectory: homeDirectory) else {
            return false
        }
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-nsbackup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }
        let namespaceURL = stagingDir.appendingPathComponent(namespaceBackupName)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let manager = try ProjectDatabaseManager.manager(
                forProjectPath: projectPath, homeDirectory: homeDirectory)
            try ProjectNamespaceTransfer.export(manager: manager, to: namespaceURL)
        } catch {
            return false
        }
        let parent = destination.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", stagingDir.path, destination.path]
        process.currentDirectoryURL = parent
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
                && FileManager.default.fileExists(atPath: destination.path)
        } catch {
            return false
        }
    }

    /// Restore a previously exported .zip into the project's namespace.
    /// Never touches files outside the global database.
    /// `homeDirectory` — дом базы проекта (DI для тестов; прод — реальный home).
    @discardableResult
    /// - Input: `archiveURL` — URL, `projectPath` — String, `homeDirectory` — URL
    /// - Output: Bool
    /// - What: Restore a previously exported .zip into the project's namespace. Never touches files outside the global database. `homeDirectory` — дом базы проекта (DI для тестов; прод — реальный home).
    /// - Dependencies: `FileManager.default`, `ProjectDatabaseManager.evictProject`, `Process`, `ProjectDatabaseManager.manager`, `ProjectNamespaceTransfer.replace`
    package static func importBackup(from archiveURL: URL, projectPath: String,
                             homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else { return false }
        // Drop any pooled connection first: the archive replaces namespace
        // tables that an open manager may still hold handles on.
        ProjectDatabaseManager.evictProject(projectPath: projectPath, homeDirectory: homeDirectory)
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archiveURL.path, stagingDir.path]
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return false }
        } catch {
            return false
        }
        let namespaceURL = stagingDir.appendingPathComponent(namespaceBackupName)
        guard FileManager.default.fileExists(atPath: namespaceURL.path) else {
            // Архивы старого формата (только `.mycoder/`) не импортируются:
            // владелец выбрал чистые данные вместо миграции.
            return false
        }
        do {
            let manager = try ProjectDatabaseManager.manager(
                forProjectPath: projectPath, homeDirectory: homeDirectory)
            try ProjectNamespaceTransfer.replace(from: namespaceURL, into: manager)
            return true
        } catch {
            return false
        }
    }
}

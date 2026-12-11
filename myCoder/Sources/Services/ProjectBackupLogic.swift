import Foundation

/// Project backup plan (plan Раздел 8 п.29/п.30). Export bundles the project's
/// `.mycoder/` data directory (project.db + snapshots) into a single .zip via
/// the platform `ditto` tool; import restores it. User files are never touched.
///
/// Since «БАЗА ОДНА» the chats/messages live in the global database namespace,
/// not in `.mycoder/` — the archive therefore also carries
/// `namespace-backup.db` (F-R5-4), restored via `ProjectNamespaceTransfer`.
struct ProjectBackupPlan: Equatable {
    let sourceDir: URL
    let archiveName: String
}

enum ProjectBackupLogic {

    /// Compute what a backup contains and its archive name.
    static func plan(projectPath: String) -> ProjectBackupPlan {
        let sourceDir = ProjectDatabaseLocator.projectMimoDir(projectPath: projectPath)
        let folderName = (projectPath as NSString).lastPathComponent
        return ProjectBackupPlan(sourceDir: sourceDir,
                                 archiveName: "\(folderName)-mycoder-backup.zip")
    }

    /// Имя файла namespace в архиве (корень архива, рядом с содержимым .mycoder).
    static let namespaceBackupName = "namespace-backup.db"

    /// Export the project's `.mycoder/` directory to a .zip at `destination`.
    /// Uses `/usr/bin/ditto -c -k` (macOS built-in, no third-party deps).
    /// `homeDirectory` — дом базы проекта (DI для тестов; прод — реальный home).
    @discardableResult
    static func export(projectPath: String, to destination: URL,
                       homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let plan = ProjectBackupLogic.plan(projectPath: projectPath)
        guard FileManager.default.fileExists(atPath: plan.sourceDir.path) else { return false }
        // Namespace в глобальной базе: без него бэкап не содержит чаты вообще.
        // ditto не архивирует несколько источников — собираем staging-дерево:
        // staging/.mycoder (копия) + staging/namespace-backup.db.
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-nsbackup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }
        let namespaceURL = stagingDir.appendingPathComponent(namespaceBackupName)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: plan.sourceDir,
                to: stagingDir.appendingPathComponent(".mycoder"))
            let manager = try ProjectDatabaseManager.manager(
                forProjectPath: projectPath, homeDirectory: homeDirectory)
            try ProjectNamespaceTransfer.export(manager: manager, to: namespaceURL)
        } catch {
            return false
        }
        let parent = plan.sourceDir.deletingLastPathComponent()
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

    /// Restore a previously exported .zip into the project's `.mycoder/`
    /// directory and its database namespace. Never touches files outside
    /// the project's `.mycoder/` directory and its namespace.
    /// `homeDirectory` — дом базы проекта (DI для тестов; прод — реальный home).
    @discardableResult
    static func importBackup(from archiveURL: URL, projectPath: String,
                             homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let plan = ProjectBackupLogic.plan(projectPath: projectPath)
        guard FileManager.default.fileExists(atPath: archiveURL.path) else { return false }
        // Drop any pooled connection first: the archive replaces files that an
        // open ProjectDatabaseManager may still hold handles on (SQLite would
        // otherwise read the old inode → disk I/O error).
        ProjectDatabaseManager.evictProject(projectPath: projectPath)
        // Распаковываем в staging: архив может нести и .mycoder, и namespace.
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
        // .mycoder из архива — на место (полная замена каталога).
        let extractedMimo = stagingDir.appendingPathComponent(".mycoder")
        do {
            if FileManager.default.fileExists(atPath: extractedMimo.path) {
                try? FileManager.default.removeItem(at: plan.sourceDir)
                try FileManager.default.createDirectory(
                    at: plan.sourceDir.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: extractedMimo, to: plan.sourceDir)
            } else {
                // Старый layout: содержимое .mycoder в корне архива.
                try? FileManager.default.removeItem(at: plan.sourceDir)
                try FileManager.default.createDirectory(at: plan.sourceDir, withIntermediateDirectories: true)
                for name in try FileManager.default.contentsOfDirectory(atPath: stagingDir.path)
                where name != namespaceBackupName {
                    try FileManager.default.moveItem(
                        at: stagingDir.appendingPathComponent(name),
                        to: plan.sourceDir.appendingPathComponent(name))
                }
            }
        } catch {
            return false
        }
        // Namespace из архива (новые бэкапы): старые архивы без него
        // восстанавливают только .mycoder, как раньше.
        let namespaceURL = stagingDir.appendingPathComponent(namespaceBackupName)
        if FileManager.default.fileExists(atPath: namespaceURL.path) {
            do {
                let manager = try ProjectDatabaseManager.manager(
                    forProjectPath: projectPath, homeDirectory: homeDirectory)
                try ProjectNamespaceTransfer.replace(from: namespaceURL, into: manager)
            } catch {
                return false
            }
        }
        return true
    }
}

import Foundation
import SQLite
import MyCoderCore

/// Exact project-scoped export and confirmed removal. Snapshot-copy, restore,
/// and size primitives remain in ProjectNamespaceTransfer.
extension ProjectNamespaceTransfer {
    /// Экспорт namespace проекта в отдельный SQLite-файл.
    ///
    /// Вход: менеджер проекта (единая база), URL назначения.
    /// Выход: нет (dest создаётся/перезаписывается атомарно: временный файл
    /// переименовывается только после полной успешной копии — F-R5-5).
    /// Зависимости: `namespaceObjects`, SQLite.
    /// - Input: `manager` — ProjectDatabaseManager, `destinationURL` — URL
    /// - Output: нет
    /// - What: Экспорт namespace проекта в отдельный SQLite-файл.
    /// - Dependencies: `ProjectDatabaseManager`, `FileManager.default`, `ObjCBool`, `ProjectNamespaceTransfer`, `NSLocalizedDescriptionKey`, `Connection`
    package static func export(manager: ProjectDatabaseManager, to destinationURL: URL) throws {
        try exportSnapshot(from: manager.databaseFileURL, prefix: manager.tablePrefix, to: destinationURL)
    }

    /// - Input: Exact source database and namespace, destination file.
    /// - Output: Atomically published snapshot.
    /// - What: Copy committed namespace bytes without opening a write-capable project manager.
    /// - Dependencies: copySnapshot, publishBackup.
    private static func exportSnapshot(from sourceURL: URL, prefix: String, to destinationURL: URL) throws {
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: destinationURL.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            throw NSError(
                domain: "ProjectNamespaceTransfer", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "backup destination is a directory: \(destinationURL.path)"])
        }
        // Атомарно: пишем во временный файл рядом; частичный файл никогда не
        // становится назначением (раньше он оставался самым свежим бэкапом
        // и restoreLatestBackup выбирал именно его).
        let tempURL = destinationURL.appendingPathExtension("tmp-\(UUID().uuidString)")
        // Временный файл с новым UUID заранее не существует; после переноса его
        // уже нет, а оставшийся после ошибки удаляется — сбой удаления виден в логе.
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                AppLog.attempt("Delete temporary backup \(tempURL.lastPathComponent)") {
                    try FileManager.default.removeItem(at: tempURL)
                }
            }
        }
        do {
            let dest = try Connection(tempURL.path)
            try copySnapshot(from: sourceURL, prefix: prefix, to: dest)
            // Закрываем SQLite до публикации файла.
        }
        try publishBackup(tempURL, destinationURL)
    }

    /// Удалить все таблицы/индексы/триггеры namespace проекта.
    ///
    /// Вход: менеджер проекта.
    /// Выход: нет.
    /// Зависимости: `namespaceObjects`, SQLite.
    /// - Input: `manager` — ProjectDatabaseManager
    /// - Output: нет
    /// - What: Удалить все таблицы/индексы/триггеры namespace проекта.
    /// - Dependencies: `ProjectDatabaseManager`, `DROP`, `TRIGGER`, `IF`, `EXISTS`, `INDEX`
    package static func dropNamespace(_ manager: ProjectDatabaseManager) throws {
        try dropNamespace(from: manager.db, prefix: manager.tablePrefix)
        ProjectSideTableSchema.resetCaches()
    }

    /// Immutable confirmation for one exact registry row and its namespace in the same database.
    package struct DeletionTarget: Sendable, Equatable {
        fileprivate let databaseIdentity: ObjectIdentifier
        fileprivate let generation: DatabaseStartupReadReceipt
        fileprivate let sourceURL: URL
        package let homeDirectory: URL
        fileprivate let id: String
        package let path: String
        fileprivate let stableID: String
        package let backupPath: String
        fileprivate let prefix: String
        package let hasNamespace: Bool
    }

    /// - Input: Presented registry ID/path, captured application database, and its configured home.
    /// - Output: Exact registry row identity and namespace presence or a failure.
    /// - What: Refuse foreign app databases, relinked entries and ambiguous namespace owners before backup.
    /// - Dependencies: DatabaseManager, Connection.
    package static func captureDeletionTarget(
        id: String, path: String, database: DatabaseManager, homeDirectory: URL
    ) throws -> DeletionTarget {
        try database.lifecycleLock.withLock {
            let expectedURL = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: homeDirectory)
            guard !database.isInMemory, FileManager.default.fileExists(atPath: expectedURL.path),
                  ChatSession.normalizedPath(database.dbPath).utf8.elementsEqual(
                    ChatSession.normalizedPath(expectedURL.path).utf8),
                  let db = database.db else { throw deletionTargetChanged() }
            return try readDeletionTarget(id: id, path: path, database: database,
                                          db: db, sourceURL: expectedURL, homeDirectory: homeDirectory)
        }
    }

    /// - Input: Captured app database and target from before the alert, cancellation predicate.
    /// - Output: None; failure leaves the registry and namespace unchanged.
    /// - What: Keep the connection lifecycle and SQLite writer locked during backup and exact removal.
    /// - Dependencies: SQLite, readDeletionTarget, exportSnapshot, dropNamespace.
    package static func removeConfirmedProject(
        _ target: DeletionTarget, database: DatabaseManager, shouldCancel: () -> Bool = { false }
    ) throws {
        try database.lifecycleLock.withLock {
            guard let db = database.db, ObjectIdentifier(db) == target.databaseIdentity else {
                throw deletionTargetChanged()
            }
            try db.transaction(.immediate) {
                guard database.db === db,
                      try readDeletionTarget(id: target.id, path: target.path, database: database, db: db,
                                             sourceURL: target.sourceURL, homeDirectory: target.homeDirectory) == target else {
                    throw deletionTargetChanged()
                }
                guard !shouldCancel() else { throw CancellationError() }
                if target.hasNamespace {
                    try preserveLockedSnapshot(target)
                    guard !shouldCancel() else { throw CancellationError() }
                    try dropNamespace(from: db, prefix: target.prefix)
                }
                let project = database.projects.filter(
                    database.projectId == target.id && database.projectPath == target.path
                )
                guard try db.run(project.delete()) == 1,
                      database.preparedReceipt(for: db) == target.generation else { throw deletionTargetChanged() }
                guard !shouldCancel() else { throw CancellationError() }
            }
        }
        if target.hasNamespace { ProjectSideTableSchema.resetCaches() }
    }

    /// - Input: Previously removed target and current application database.
    /// - Output: True only for the original database generation with the registration still absent.
    /// - What: Prevent delayed UI completion from clearing a re-created project's selection.
    /// - Dependencies: DatabaseManager, SQLite.
    package static func isDeletedRegistrationStillAbsent(
        _ target: DeletionTarget, database: DatabaseManager
    ) throws -> Bool {
        try database.lifecycleLock.withLock {
            guard let db = database.db, ObjectIdentifier(db) == target.databaseIdentity,
                  database.preparedReceipt(for: db) == target.generation else { return false }
            let registration = database.projects.filter(
                database.projectId == target.id || database.projectPath == target.path
            )
            return try db.pluck(registration) == nil
        }
    }

    /// - Input: Exact target under SQLite's immediate writer lock.
    /// - Output: Published and preserved backup of the committed namespace about to be removed.
    /// - What: Read only the selected namespace without releasing the source write lock.
    /// - Dependencies: exportSnapshot, ProjectAutoBackupLogic.
    private static func preserveLockedSnapshot(_ target: DeletionTarget) throws {
        let folder = ProjectAutoBackupLogic.backupDirectory(
            projectPath: target.backupPath, homeDirectory: target.homeDirectory
        )
        let backup = folder.appendingPathComponent("backup-\(UUID().uuidString).db")
        // The immediate transaction owns the source writer lock, but has not changed
        // any rows. The separate read-only snapshot sees exactly those committed bytes.
        try exportSnapshot(from: target.sourceURL, prefix: target.prefix, to: backup)
        _ = try ProjectAutoBackupLogic.preserveCreatedBackup(
            backup, projectPath: target.backupPath, homeDirectory: target.homeDirectory
        )
    }

    /// - Input: Target ID/path and the same registry connection used for deletion.
    /// - Output: A current confirmation identity or an error.
    /// - What: Match bytes, reject a second registry row mapping to the namespace, and check presence without swallowing errors.
    /// - Dependencies: DatabaseManager, ProjectDatabaseManager, SQLiteSafeQuery.
    private static func readDeletionTarget(
        id: String, path: String, database: DatabaseManager, db: Connection,
        sourceURL: URL, homeDirectory: URL
    ) throws -> DeletionTarget {
        guard path.hasPrefix("/"), let generation = database.preparedReceipt(for: db) else {
            throw deletionTargetChanged()
        }
        let project = database.projects.filter(database.projectId == id && database.projectPath == path)
        guard let row = try db.pluck(project),
              row[database.projectId].utf8.elementsEqual(id.utf8),
              row[database.projectPath].utf8.elementsEqual(path.utf8),
              let stableID = row[database.projectStableId], !stableID.isEmpty else { throw deletionTargetChanged() }
        let backupPath = ChatSession.normalizedPath(path)
        guard backupPath != "/" else { throw deletionTargetChanged() }
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: backupPath)
        let otherProjects = database.projects.filter(database.projectId != id).select(database.projectPath)
        for other in try SQLiteSafeQuery.rows(db.prepareRowIterator(otherProjects)) {
            let otherPath = ChatSession.normalizedPath(other[database.projectPath])
            if ProjectDatabaseManager.resolveNamespacePrefix(projectPath: otherPath) == prefix {
                throw deletionTargetChanged()
            }
        }
        let rows = try db.prepare(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
            "\(prefix)_project_metadata"
        )
        let hasNamespace = try rows.failableNext() != nil
        if !hasNamespace {
            let owned = try namespaceObjects(db, prefix: prefix)
                .filter { $0.tblName.hasPrefix(prefix + "_") }
            // An incomplete namespace is neither proven empty nor backed up.
            guard owned.isEmpty else { throw deletionTargetChanged() }
        }
        return .init(databaseIdentity: ObjectIdentifier(db), generation: generation, sourceURL: sourceURL,
                     homeDirectory: homeDirectory, id: id, path: path, stableID: stableID,
                     backupPath: backupPath, prefix: prefix, hasNamespace: hasNamespace)
    }

    /// - Input: None.
    /// - Output: A recoverable error for a stale or foreign target.
    /// - What: Explain why no project was removed.
    /// - Dependencies: Foundation.
    private static func deletionTargetChanged() -> NSError {
        NSError(domain: "myCoder.ProjectDeletion", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The selected project or database changed. Confirm deletion again."])
    }

    /// - Input: Existing database connection and project namespace.
    /// - Output: None.
    /// - What: Drop only objects whose owning table starts with the exact prefix and separator.
    /// - Dependencies: namespaceObjects, quotedIdentifier, SQLite.
    private static func dropNamespace(from db: Connection, prefix: String) throws {
        let objects = try namespaceObjects(db, prefix: prefix).filter { $0.tblName.hasPrefix(prefix + "_") }
        for object in objects.reversed() where object.type != "table" {
            if object.type == "trigger" {
                try db.execute("DROP TRIGGER IF EXISTS \(quotedIdentifier(object.name))")
            } else if object.type == "index" {
                try db.execute("DROP INDEX IF EXISTS \(quotedIdentifier(object.name))")
            }
        }
        for object in objects where object.type == "table" {
            try db.execute("DROP TABLE IF EXISTS \(quotedIdentifier(object.name))")
        }
    }

}

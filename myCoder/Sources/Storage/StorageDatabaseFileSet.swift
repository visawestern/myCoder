import Foundation

/// A file set for one size inventory or one compaction action. Several
/// project namespaces can refer to the same physical SQLite database.
package struct StorageDatabaseFileSet {
    private struct FileIdentity: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    private var seenPaths: Set<String> = []
    private var seenFiles: Set<FileIdentity> = []

    package init() {}

    /// - Input: a persistent database URL or nil for an in-memory database.
    /// - Output: bytes not counted yet in this size inventory.
    /// - What: counts the main file and each existing sidecar once.
    /// - Dependencies: StorageResetDatabaseMember, FileManager.
    package mutating func uncountedBytes(for databaseURL: URL?) -> UInt64 {
        guard let databaseURL else { return 0 }
        let path = databaseURL.standardizedFileURL.resolvingSymlinksInPath().path
        var size: UInt64 = 0
        for member in StorageResetDatabaseMember.allCases {
            size += visit(URL(fileURLWithPath: path + member.rawValue)).bytes
        }
        return size
    }

    /// - Input: a persistent database URL or nil for an in-memory handle.
    /// - Output: true for the first compaction attempt per physical file.
    /// - What: reserves the attempt before VACUUM so failure cannot cause duplicates.
    /// - Dependencies: FileManager, action-local tracking.
    package mutating func claimVacuum(for databaseURL: URL?) -> Bool {
        guard let databaseURL else { return true }
        return visit(databaseURL).first
    }

    /// - Input: one DB file or sidecar.
    /// - Output: first visit and byte count for a regular file.
    /// - What: deduplicates by path (even if unavailable), then by device/inode.
    /// - Dependencies: FileManager.attributesOfItem, Set.
    private mutating func visit(_ url: URL) -> (first: Bool, bytes: UInt64) {
        let path = url.standardizedFileURL.path
        guard seenPaths.insert(path).inserted else { return (false, 0) }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        if resolved != path && !seenPaths.insert(resolved).inserted { return (false, 0) }

        // Missing sidecars are routine; an unavailable file contributes zero bytes.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved) else { return (true, 0) }
        if let device = attrs[.systemNumber] as? NSNumber,
           let inode = attrs[.systemFileNumber] as? NSNumber,
           !seenFiles.insert(FileIdentity(device: device.uint64Value, inode: inode.uint64Value)).inserted {
            return (false, 0)
        }
        guard attrs[.type] as? FileAttributeType == .typeRegular else { return (true, 0) }
        return (true, (attrs[.size] as? NSNumber)?.uint64Value ?? 0)
    }
}

/// One compaction pass, shared by the settings action and bulk chat cleanup.
package enum StorageDatabaseCompaction {
    /// - Input: the app handle first, project handles and a failure reporter.
    /// - Output: none; compacts each physical database at most once.
    /// - What: claims the file before calling SQLite, so no later namespace retries a failure.
    /// - Dependencies: StorageDatabaseFileSet, ProjectDatabaseManager.
    package static func run(
        appURL: URL?, appVacuum: () throws -> Void, projects: [ProjectDatabaseManager],
        onFailure: (String, any Error) -> Void
    ) {
        var files = StorageDatabaseFileSet()
        vacuum(appURL, label: "vacuum", using: appVacuum, files: &files, onFailure: onFailure)
        for project in projects {
            vacuum(project.databaseFileURL, label: "project vacuum", using: project.vacuum,
                   files: &files, onFailure: onFailure)
        }
    }

    /// - Input: a handle's URL, operation label, and the current pass's file claims.
    /// - Output: none; any failure is reported without retrying through another handle.
    /// - What: ties the actual SQLite operation to its physical-file claim.
    /// - Dependencies: StorageDatabaseFileSet.claimVacuum.
    private static func vacuum(
        _ url: URL?, label: String, using operation: () throws -> Void,
        files: inout StorageDatabaseFileSet, onFailure: (String, any Error) -> Void
    ) {
        guard files.claimVacuum(for: url) else { return }
        do {
            try operation()
        } catch {
            onFailure(label, error)
        }
    }
}

extension DatabaseManager {
    /// Persistent location, if any, without opening or replacing the database.
    package var persistentDatabaseURL: URL? {
        isInMemory ? nil : URL(fileURLWithPath: dbPath)
    }
}

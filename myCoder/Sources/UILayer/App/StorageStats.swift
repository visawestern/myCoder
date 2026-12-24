import Foundation
import MyCoderServices
import MyCoderStorage

/// Размеры базы и снимков и число чатов по проектам для экрана хранилища.
package struct StorageStats {
    package let databaseSize: UInt64
    package let snapshotSize: UInt64
    package let messageCount: Int
    package let sessionCountsByProject: [(projectId: String, active: Int, archived: Int)]
    
    /// - Input: URLs of already opened databases, their separate logical counts, and a deferred snapshot-size read.
    /// - Output: the exact totals and per-project rows displayed by the storage card.
    /// - What: reads file attributes once per physical database and sidecar, without opening or mutating storage.
    /// - Dependencies: StorageDatabaseFileSet, ProjectStorageStatsLogic.
    package static func inventory(
        databaseURLs: [URL], global: ProjectStorageStatsLogic.Snapshot,
        projects: [ProjectStorageStatsLogic.Snapshot], snapshotSize: @autoclosure () -> UInt64
    ) -> StorageStats {
        var files = StorageDatabaseFileSet()
        let databaseSize = databaseURLs.reduce(into: UInt64(0)) { size, url in
            size += files.uncountedBytes(for: url)
        }
        // Preserve the production order: measure database files before reading snapshot bytes.
        let aggregate = ProjectStorageStatsLogic.aggregate(
            global: global, projects: projects, snapshotSize: snapshotSize()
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

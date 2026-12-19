import Foundation

/// Размеры базы и снимков и число чатов по проектам для экрана хранилища.
package struct StorageStats {
    package let databaseSize: UInt64
    package let snapshotSize: UInt64
    package let messageCount: Int
    package let sessionCountsByProject: [(projectId: String, active: Int, archived: Int)]
    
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

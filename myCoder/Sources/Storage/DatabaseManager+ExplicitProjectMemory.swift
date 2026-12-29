import Foundation
import SQLite
import MyCoderCore

/// Captured from an explicit user note in one mounted project chat.
package struct ExplicitProjectMemoryScope: Sendable {
    let sessionID: String
    let sessionDirectory: String
    let projectID: String
    let projectRoot: String

    /// - Input: actual chat and project identities captured by the composer.
    /// - Output: a bounded exact scope, never inferred from a fallback directory.
    /// - What: refuse standalone/empty and ambiguous lexical roots.
    /// - Dependencies: PassiveRecordedFileJournalScope and checked UTF-8 lengths.
    package init?(sessionID: String?, sessionDirectory: String?, projectID: String?, projectRoot: String?) {
        guard let sessionID, let sessionDirectory, let projectID, let projectRoot,
              !projectID.isEmpty, !sessionDirectory.isEmpty,
              PassiveVisualHistorySQL.isDirectory(projectID), PassiveVisualHistorySQL.isDirectory(sessionDirectory),
              PassiveRecordedFileJournalScope(sessionID: sessionID, projectRoot: projectRoot,
                                              workspaceRoot: projectRoot) != nil else { return nil }
        self.sessionID = sessionID
        self.sessionDirectory = sessionDirectory
        self.projectID = projectID
        self.projectRoot = projectRoot
    }

    /// - Input: the already prepared app connection inside one transaction.
    /// - Output: exact persisted project, directory and route ownership.
    /// - What: reject collisions, reassigned rows and foreign project IDs before any write.
    /// - Dependencies: SQLite binary equality and the existing session ownership query.
    fileprivate func isOwned(on connection: Connection) throws -> Bool {
        guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: sessionID, projectRoot: projectRoot,
                                                       directory: sessionDirectory) else { return false }
        let exact = try connection.scalar("""
            SELECT COUNT(*) FROM sessions WHERE id = ? COLLATE BINARY AND project_id = ? COLLATE BINARY
            """, sessionID, projectID) as? Int64
        return exact == 1
    }
}

extension DatabaseManager {
    /// - Input: one user-entered project memory note, its captured owner, and the exact storage stamp.
    /// - Output: the same-connection post-write stamp, or nil when the scope is no longer owned.
    /// - What: revalidate exact ownership in the same SQLite transaction that writes the existing memory namespace.
    /// - Dependencies: lifecycleLock, prepared storage stamp and ProjectMemoryStore.
    package func saveExplicitProjectMemory(_ chunk: ProjectMemoryChunk, scope: ExplicitProjectMemoryScope,
                                           expectedStorage: LocalCommandStorageStamp) throws -> LocalCommandStorageStamp? {
        guard chunk.projectID.utf8.elementsEqual(scope.projectRoot.utf8),
              !chunk.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ChatSession.normalizedPath(scope.projectRoot).utf8.elementsEqual(scope.projectRoot.utf8) else { return nil }
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: scope.projectRoot)
        return try lifecycleLock.withLock {
            guard let connection = db else { return nil }
            var stored: LocalCommandStorageStamp?
            try connection.transaction(.immediate) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation)
                        == expectedStorage,
                      try scope.isOwned(on: connection) else { return }
                try ProjectMemoryStore.createSchema(connection, prefix: prefix)
                try ProjectMemoryStore(db: connection, prefix: prefix).upsert(chunk)
                guard let stamp = localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation)
                else { throw DatabaseError.notInitialized }
                stored = stamp
            }
            return stored
        }
    }
}

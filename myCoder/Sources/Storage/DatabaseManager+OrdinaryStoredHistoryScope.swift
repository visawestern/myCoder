import Foundation
import SQLite

/// Captured storage identity for one already chosen chat; not a selection or
/// permission to act. The exact stored owner is read from sessions, not from
/// a mutable global workspace or an assumed project path alias.
package struct OrdinaryStoredHistoryScope: Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
}

extension DatabaseManager {
    /// - Input: Captured session ID, directory and expected startup receipt.
    /// - Output: Exact persisted project/session owner and schema stamp.
    /// - What: Resolve stored owner in one bounded indexed read and reject connection replacement.
    /// - Dependencies: SQLite, preparedReceipt.
    package func readOrdinaryHistoryScope(sessionID: String, expectedDirectory: String,
                                         expectedGeneration: DatabaseStartupReadReceipt)
        throws -> OrdinaryStoredHistoryScope {
        guard !sessionID.isEmpty, !sessionID.utf8.contains(0), !expectedDirectory.utf8.contains(0)
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        guard let connection = db else { throw DatabaseError.notInitialized }
        guard preparedReceipt(for: connection) == expectedGeneration else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }
        var result: OrdinaryStoredHistoryScope?
        try connection.transaction(.deferred) {
            guard let schema = try connection.scalar("PRAGMA schema_version") as? Int64 else {
                throw OrdinaryStoredHistoryReadError.storageChanged
            }
            let statement = try connection.prepare("""
                SELECT CAST(id AS BLOB), CAST(project_id AS BLOB), CAST(directory AS BLOB)
                FROM sessions WHERE id = ? COLLATE BINARY AND directory = ? COLLATE BINARY
                  AND typeof(id) = 'text' AND typeof(project_id) = 'text' AND typeof(directory) = 'text'
                """, sessionID, expectedDirectory)
            guard let record = try statement.failableNext() else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
            /// - Input: One SQLite BLOB identity value.
            /// - Output: Exact UTF-8 string or malformed-owner error.
            /// - What: Reject lossy identity decoding.
            /// - Dependencies: SQLite.Blob, Foundation UTF-8.
            func text(_ cell: Binding?) -> String? {
                guard let blob = cell as? Blob, !blob.bytes.contains(0),
                      let text = String(bytes: blob.bytes, encoding: .utf8),
                      text.utf8.elementsEqual(blob.bytes) else { return nil }
                return text
            }
            guard record.count == 3, let session = text(record[0]), let project = text(record[1]),
                  !project.isEmpty, let directory = text(record[2]),
                  session.utf8.elementsEqual(sessionID.utf8),
                  directory.utf8.elementsEqual(expectedDirectory.utf8),
                  try statement.failableNext() == nil else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            result = .init(owner: .init(sessionID: session, storedProjectID: project, storedDirectory: directory),
                           storage: .init(generation: expectedGeneration, schemaVersion: schema))
        }
        guard let result, preparedReceipt(for: connection) == expectedGeneration,
              try connection.scalar("PRAGMA schema_version") as? Int64 == result.storage.schemaVersion,
              preparedReceipt(for: connection) == expectedGeneration
        else { throw OrdinaryStoredHistoryReadError.storageChanged }
        return result
    }
}

extension DatabaseBridge {
    /// Off the UI actor, resolve the exact already-captured directory and chat
    /// on the prepared connection. The subsequent snapshot repeats ownership
    /// validation, and the caller must recheck the active turn after awaiting.
    /// - Input: Captured session ID, directory and expected startup receipt.
    /// - Output: Exact stored scope or cancellation/SQL failure.
    /// - What: Forward the exact scope lookup off the UI thread and recheck cancellation.
    /// - Dependencies: DatabaseManager.readOrdinaryHistoryScope, checked continuation.
    package func prepareOrdinaryHistoryScope(sessionID: String, expectedDirectory: String,
                                            expectedGeneration: DatabaseStartupReadReceipt)
        async throws -> OrdinaryStoredHistoryScope {
        try Task.checkCancellation()
        let manager = db
        let scope: OrdinaryStoredHistoryScope
        do {
            scope = try await withCheckedThrowingContinuation { continuation in
                manager.queue.async {
                    do {
                        continuation.resume(returning: try manager.readOrdinaryHistoryScope(
                            sessionID: sessionID, expectedDirectory: expectedDirectory,
                            expectedGeneration: expectedGeneration))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        guard manager.startupReadReceipt == expectedGeneration else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }
        return scope
    }
}

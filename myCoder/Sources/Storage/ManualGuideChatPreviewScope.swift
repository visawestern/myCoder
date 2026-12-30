import Foundation
import MyCoderCore
import SQLite

/// Exact saved chat identity for a read-only manual guide chooser. No inferred
/// project from cwd, no legacy empty standalone identity, and no write authority.
package struct ManualGuideChatPreviewScope: Sendable, Equatable {
    fileprivate let sessionID: String
    fileprivate let projectID: String
    fileprivate let projectRoot: String
    fileprivate let directory: String

    /// - Input: the selected scene's actual optional project and saved chat.
    /// - Output: a bounded exact project or reserved standalone selection.
    /// - What: nil project is allowed only for the explicit standalone sentinel.
    /// - Dependencies: the ordinary stored session identity and binary SQL checks.
    package init?(sessionID: String?, projectID: String?, projectRoot: String?, sessionDirectory: String?) {
        guard let sessionID, let directory = sessionDirectory, !directory.isEmpty,
              PassiveVisualHistorySQL.isIdentifier(sessionID), PassiveVisualHistorySQL.isDirectory(directory) else { return nil }
        let standalone = ChatSession.standaloneProjectKey
        let root: String
        let id: String
        switch (projectID, projectRoot) {
        case (nil, nil):
            guard directory.utf8.elementsEqual(standalone.utf8) else { return nil }
            id = standalone
            root = standalone
        case let (projectID?, projectRoot?):
            guard PassiveVisualHistorySQL.isIdentifier(projectID), !projectRoot.isEmpty,
                  PassiveVisualHistorySQL.isDirectory(projectRoot) else { return nil }
            let standaloneID = projectID.utf8.elementsEqual(standalone.utf8)
            let standaloneRoot = projectRoot.utf8.elementsEqual(standalone.utf8)
            guard standaloneID == standaloneRoot,
                  !standaloneID || directory.utf8.elementsEqual(standalone.utf8) else { return nil }
            guard standaloneID || !directory.utf8.elementsEqual(standalone.utf8) else { return nil }
            id = projectID
            root = projectRoot
        default: return nil
        }
        self.sessionID = sessionID
        self.projectID = id
        self.projectRoot = root
        self.directory = directory
    }

    /// - Input: two exact captured scopes.
    /// - Output: byte-identical owner tuple only.
    /// - What: rejects canonically equivalent but byte-distinct paths and IDs.
    /// - Dependencies: UTF-8 byte equality.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID.utf8.elementsEqual(rhs.sessionID.utf8)
            && lhs.projectID.utf8.elementsEqual(rhs.projectID.utf8)
            && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
            && lhs.directory.utf8.elementsEqual(rhs.directory.utf8)
    }

    /// - Input: one exact prepared SQLite read snapshot.
    /// - Output: true for the same root, route, project and ordinary saved chat.
    /// - What: explicitly rejects archived or parent-managed chat rows, with no file access.
    /// - Dependencies: existing exact passive session proof and binary predicates.
    fileprivate func owns(on connection: Connection) throws -> Bool {
        guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: sessionID,
            projectRoot: projectRoot, directory: directory) else { return false }
        return try connection.scalar("""
            SELECT 1 FROM main.sessions WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY
            AND directory=? COLLATE BINARY AND parent_session_id IS NULL AND is_archived=0 LIMIT 1
            """, sessionID, projectID, directory) as? Int64 == 1
    }
}

/// Denial-only chooser visit: any observed intervening DB write revokes it.
/// Not a durable incarnation or a standalone grant of edit authority. The
/// explicit Add is admitted separately and rechecks this receipt at its write.
package struct ManualGuideChatPreviewReceipt: Equatable, Sendable {
    package let scope: ManualGuideChatPreviewScope
    package let storage: LocalCommandStorageStamp
    fileprivate let manager: ObjectIdentifier
    fileprivate let observedWrites: PassiveVisualHistoryReadStamp

    /// - Input: one supplied saved-chat identifier.
    /// - Output: true for the byte-exact bound session only.
    /// - What: reject an authority transfer to another identity.
    /// - Dependencies: UTF-8 comparison.
    package func matchesSessionID(_ sessionID: String) -> Bool {
        scope.sessionID.utf8.elementsEqual(sessionID.utf8)
    }
}

extension DatabaseManager {
    /// - Input: an existing exact scene scope and its captured prepared schema.
    /// - Output: a read-only chooser witness, or nil if storage is unavailable or foreign.
    /// - What: no history, prompt, settings, draft mutation, or new schema.
    /// - Dependencies: the same physical connection's conservative write stamp and exact owner.
    package func captureManualGuideChatPreview(scope: ManualGuideChatPreviewScope,
        expectedStorage: LocalCommandStorageStamp) throws -> ManualGuideChatPreviewReceipt? {
        try manualGuideChatPreview(scope: scope, expectedStorage: expectedStorage, requiredWrites: nil)
    }

    /// - Input: the original chooser witness, never an automatically rebound session id.
    /// - Output: false after an observed write, disconnect, schema or owner change.
    /// - What: fail closed for display only, not a transaction for future draft writes.
    /// - Dependencies: exact same-manager identity and prepared snapshot.
    package func isManualGuideChatPreviewCurrent(_ receipt: ManualGuideChatPreviewReceipt) throws -> Bool {
        guard receipt.manager == ObjectIdentifier(self) else { return false }
        return try manualGuideChatPreview(scope: receipt.scope, expectedStorage: receipt.storage,
            requiredWrites: receipt.observedWrites) == receipt
    }

    /// - Input: immutable local scope, storage and optional previous write stamp.
    /// - Output: exact read-only receipt or nil on observed mutation.
    /// - What: fence current session ownership before and after the SQLite read snapshot.
    /// - Dependencies: existing passive snapshot helper and prepared connection.
    private func manualGuideChatPreview(scope: ManualGuideChatPreviewScope, expectedStorage: LocalCommandStorageStamp,
        requiredWrites: PassiveVisualHistoryReadStamp?) throws -> ManualGuideChatPreviewReceipt? {
        let generation = expectedStorage.generation
        let result: ManualGuideChatPreviewReceipt? = try withPassiveVisualSnapshot(generation: generation,
            requiredStamp: requiredWrites) { connection, stamp in
            guard localCommandStorageStamp(on: connection, expectedGeneration: generation) == expectedStorage,
                  try scope.owns(on: connection),
                  localCommandStorageStamp(on: connection, expectedGeneration: generation) == expectedStorage else { return nil }
            return .init(scope: scope, storage: expectedStorage, manager: ObjectIdentifier(self), observedWrites: stamp)
        }
        // Recheck after the deferred read ends as well: another connection's
        // commit may not appear while the read snapshot still owns its old view.
        guard let result, let connection = db, preparedReceipt(for: connection) == generation,
              try PassiveVisualHistorySQL.readStamp(connection) == result.observedWrites,
              localCommandStorageStamp(on: connection, expectedGeneration: generation) == expectedStorage,
              preparedReceipt(for: connection) == generation else { return nil }
        return result
    }

    /// - Input: admitted draft fields and the exact original chooser read receipt.
    /// - Output: committed display-cache witness or nil on revoked ownership.
    /// - What: verify the original owner inside the write transaction and update both fields only;
    ///   a reset, same-ID replacement or intervening write revokes the old receipt.
    /// - Dependencies: lifecycle lock, SQLite immediate transaction and exact session scope.
    package func writeManualGuideDraft(sessionID: String, text: String?, attachmentsJSON: String?,
        expected receipt: ManualGuideChatPreviewReceipt) throws -> ManualGuideChatPreviewReceipt? {
        guard receipt.manager == ObjectIdentifier(self),
              receipt.matchesSessionID(sessionID) else { return nil }
        return try lifecycleLock.withLock {
            guard let connection = db else { return nil }
            var committed: ManualGuideChatPreviewReceipt?
            try connection.transaction(.immediate) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: receipt.storage.generation)
                        == receipt.storage,
                      try PassiveVisualHistorySQL.readStamp(connection) == receipt.observedWrites,
                      try receipt.scope.owns(on: connection) else { return }
                try connection.run("""
                    UPDATE main.sessions SET draft_text=?, draft_attachments=?
                    WHERE id=? COLLATE BINARY
                    """, text, attachmentsJSON, sessionID)
                guard connection.changes == 1,
                      localCommandStorageStamp(on: connection, expectedGeneration: receipt.storage.generation)
                        == receipt.storage,
                      try receipt.scope.owns(on: connection),
                      let stamp = try PassiveVisualHistorySQL.readStamp(connection) else {
                    throw ManualGuideDraftWriteError.ownerChanged
                }
                committed = .init(scope: receipt.scope, storage: receipt.storage,
                                  manager: receipt.manager, observedWrites: stamp)
            }
            return committed
        }
    }
}

private enum ManualGuideDraftWriteError: Error {
    case ownerChanged
}

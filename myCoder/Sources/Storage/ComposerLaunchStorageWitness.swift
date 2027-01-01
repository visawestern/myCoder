import Foundation
import SQLite
import MyCoderCore

/// Before a composer handoff, attest one exact prepared DB and registered root.
/// Saved chat row/creation and permanent session identity are retained; an unsaved owner has no session.
package struct ComposerLaunchStorageWitness: Equatable, Sendable {
    fileprivate let manager: ObjectIdentifier
    fileprivate let generation: DatabaseStartupReadReceipt
    fileprivate let root: Data
    fileprivate let projectRowID: Int64?
    fileprivate let projectStableID: Data?
    fileprivate let projectCreation: Int64?
    fileprivate let savedOwner: OrdinaryStoredHistoryOwner?
    fileprivate let savedRowID: Int64?
    fileprivate let savedCreation: Int64?
    fileprivate let sessionIncarnation: Int64?

    /// - Input: exact saved history owner from actual preparation.
    /// - Output: equality to the session bound in this physical witness.
    /// - What: no pending fresh project can stand in for a persisted session.
    /// - Dependencies: byte-exact OrdinaryStoredHistoryOwner equality.
    package func belongs(to owner: OrdinaryStoredHistoryOwner) -> Bool { savedOwner == owner }
}

/// Byte-exact persisted draft fields. nil is distinct from an empty text/blob.
package struct ComposerLaunchDraftFields: Sendable {
    package let text: String?
    package let attachmentsJSON: String?

    package init(text: String?, attachmentsJSON: String?) {
        self.text = text
        self.attachmentsJSON = attachmentsJSON
    }

    /// - Input: selected SQL draft text and attachment blobs, or nil for either.
    /// - Output: true only for the identical expected bytes, with nil distinct from empty.
    /// - What: reject changed saved draft fields before a conditional replacement.
    /// - Dependencies: SQLite Binding/Blob and UTF-8 byte equality.
    fileprivate func matches(_ row: [Binding?]) -> Bool {
        guard row.count == 2, row[0] == nil || row[0] is Blob,
              row[1] == nil || row[1] is Blob else { return false }
        let rawText = (row[0] as? Blob).map { Data($0.bytes) }
        let rawAttachments = (row[1] as? Blob).map { Data($0.bytes) }
        return rawText == text.map { Data($0.utf8) }
            && rawAttachments == attachmentsJSON.map { Data($0.utf8) }
    }
}

package struct FreshComposerSessionReceipt: Sendable {
    package let root: String
    package let witness: ComposerLaunchStorageWitness
}

extension DatabaseManager {
    /// - Input: exact saved scope or unsaved original registered root and prepared generation.
    /// - Output: immutable owner witness with original row/stable/creation identities.
    /// - What: no path-only adoption of a recreated project or saved chat.
    /// - Dependencies: exact binary registry/session read and lifecycle ownership.
    package func captureComposerLaunchStorage(scope: OrdinaryStoredHistoryScope?, workspaceRoot: String?,
        expectedGeneration: DatabaseStartupReadReceipt) throws -> ComposerLaunchStorageWitness {
        let root = scope?.owner.storedProjectID ?? workspaceRoot ?? ChatSession.standaloneProjectKey
        guard !root.isEmpty, !root.utf8.contains(0),
              scope == nil || scope?.storage.generation == expectedGeneration else { throw DatabaseError.invalidData }
        return try withComposerLaunchConnection(expectedGeneration) { connection in
            var witness: ComposerLaunchStorageWitness?
            try connection.transaction(.deferred) {
                witness = try composerLaunchWitness(root: root, savedOwner: scope?.owner, generation: expectedGeneration,
                    connection: connection)
            }
            guard let witness else { throw DatabaseError.recordNotFound }
            return witness
        }
    }

    /// - Input: originally captured storage witness.
    /// - Output: true only for the exact same active registered owner and row identities.
    /// - What: no current project fallback or replacement on same root.
    /// - Dependencies: same prepared connection and bounded binary lookup.
    package func isComposerLaunchStorageCurrent(_ witness: ComposerLaunchStorageWitness) throws -> Bool {
        guard witness.manager == ObjectIdentifier(self), let root = String(data: witness.root, encoding: .utf8)
        else { return false }
        return try withComposerLaunchConnection(witness.generation) { connection in
            var current: ComposerLaunchStorageWitness?
            try connection.transaction(.deferred) {
                current = try composerLaunchWitness(root: root, savedOwner: witness.savedOwner,
                    generation: witness.generation, connection: connection)
            }
            return current == witness
        }
    }

    /// - Input: one original unsaved owner and newly allocated remote/local session ID.
    /// - Output: original root of the newly committed row; duplicate or stale owner throws.
    /// - What: insert only; never refresh existing session metadata after an ID collision.
    /// - Dependencies: exact project witness, prepared DB lifecycle, immediate transaction.
    package func insertFreshComposerSession(id: String, title: String, branch: String?,
        agentMode: String, modelID: String?, providerID: String?, contextMode: String,
        owner: ComposerLaunchStorageWitness) throws -> FreshComposerSessionReceipt {
        guard owner.manager == ObjectIdentifier(self), owner.savedOwner == nil,
              !id.isEmpty, !id.utf8.contains(0), let root = String(data: owner.root, encoding: .utf8)
        else { throw DatabaseError.invalidData }
        return try withComposerLaunchConnection(owner.generation) { connection in
            var fresh: ComposerLaunchStorageWitness?
            try connection.transaction(.immediate) {
                guard try composerLaunchWitness(root: root, savedOwner: nil, generation: owner.generation,
                    connection: connection) == owner else { throw DatabaseError.recordNotFound }
                let now = Int64(Date().timeIntervalSince1970)
                // SQLite unique constraints are the atomic collision gate. No upsert.
                try connection.run(sessions.insert(
                    sessionId <- id, sessionProjectId <- root, sessionTitle <- title,
                    sessionCreatedAt <- now, sessionUpdatedAt <- now, sessionDirectory <- root,
                    sessionBranch <- branch, sessionAgentMode <- agentMode, sessionModelId <- modelID,
                    sessionProviderId <- providerID, sessionContextMode <- contextMode))
                guard connection.changes == 1, preparedReceipt(for: connection) == owner.generation,
                      try composerLaunchWitness(root: root, savedOwner: nil, generation: owner.generation,
                        connection: connection) == owner else { throw DatabaseError.invalidData }
                let saved = OrdinaryStoredHistoryOwner(sessionID: id, storedProjectID: root, storedDirectory: root)
                fresh = try composerLaunchWitness(root: root, savedOwner: saved, generation: owner.generation,
                    connection: connection)
                guard fresh != nil else { throw DatabaseError.invalidData }
            }
            guard let fresh else { throw DatabaseError.invalidData }
            return .init(root: root, witness: fresh)
        }
    }

    /// - Input: committed human's original saved session and exact admitted draft bytes.
    /// - Output: true only when its own persisted draft was conditionally replaced.
    /// - What: a delayed clear cannot erase a replacement chat or a newer draft.
    ///   An uncertain byte match is a no-op; a trigger changing owner rolls back.
    /// - Dependencies: exact physical session, lifecycle lock, immediate transaction.
    package func replaceCommittedComposerDraft(sessionID: String, owner witness: ComposerLaunchStorageWitness,
        expected: [ComposerLaunchDraftFields], replacement: ComposerLaunchDraftFields) throws -> Bool {
        guard witness.manager == ObjectIdentifier(self), let owner = witness.savedOwner,
              owner.sessionID.utf8.elementsEqual(sessionID.utf8), (1...2).contains(expected.count)
        else { return false }
        return try withComposerLaunchConnection(witness.generation) { connection in
            var didReplace = false
            try connection.transaction(.immediate) {
                guard try matchesComposerLaunchStorage(witness, owner: owner, on: connection),
                      let before = try composerDraftFields(sessionID: sessionID, on: connection),
                      expected.contains(where: { $0.matches(before) }) else { return }
                let updated = try connection.run(sessions.filter(sessionId == sessionID).update(
                    sessionDraftText <- replacement.text, sessionDraftAttachments <- replacement.attachmentsJSON))
                guard updated == 1, try matchesComposerLaunchStorage(witness, owner: owner, on: connection),
                      let after = try composerDraftFields(sessionID: sessionID, on: connection),
                      replacement.matches(after) else { throw DatabaseError.invalidData }
                didReplace = true
            }
            return didReplace
        }
    }

    /// - Input: exact session ID and its existing SQL transaction.
    /// - Output: exactly one raw draft pair or nil.
    /// - What: compare opaque bytes, not Unicode canonicalized strings.
    /// - Dependencies: bounded binary ID lookup in the persisted session table.
    private func composerDraftFields(sessionID: String, on connection: Connection) throws -> [Binding?]? {
        let stmt = try connection.prepare("""
            SELECT CAST(draft_text AS BLOB),CAST(draft_attachments AS BLOB)
            FROM main.sessions WHERE id=? COLLATE BINARY
            """, sessionID)
        guard let row = try stmt.failableNext(), row.count == 2,
              try stmt.failableNext() == nil else { return nil }
        return row
    }

    /// - Input: original saved/fresh session witness and the same human INSERT connection.
    /// - Output: true only for the exact project/session physical owner.
    /// - What: enforce inside the caller's immediate transaction; no new handle or nested lock.
    /// - Dependencies: original database generation, exact persisted row stamp.
    func matchesComposerLaunchStorage(_ witness: ComposerLaunchStorageWitness, owner: OrdinaryStoredHistoryOwner,
        on connection: Connection) throws -> Bool {
        guard witness.manager == ObjectIdentifier(self), witness.savedOwner == owner,
              preparedReceipt(for: connection) == witness.generation,
              let root = String(data: witness.root, encoding: .utf8) else { return false }
        return try composerLaunchWitness(root: root, savedOwner: owner,
            generation: witness.generation, connection: connection) == witness
    }

    /// - Input: original standalone witness and destination after the checked in-place SQL binding.
    /// - Output: the same physical session with a newly minted incarnation in the registered project.
    /// - What: only the caller's immediate transaction can advance this owner; a fresh UI read cannot.
    /// - Dependencies: original generation, row/creation identity and v18 incarnation witness.
    func transitionedProjectlessBindingWitness(_ original: ComposerLaunchStorageWitness,
        destination: OrdinaryStoredHistoryOwner, on connection: Connection) throws -> ComposerLaunchStorageWitness? {
        guard original.manager == ObjectIdentifier(self), let old = original.savedOwner,
              old.storedProjectID == ChatSession.standaloneProjectKey,
              destination.storedProjectID != ChatSession.standaloneProjectKey,
              destination.sessionID.utf8.elementsEqual(old.sessionID.utf8),
              preparedReceipt(for: connection) == original.generation,
              let next = try composerLaunchWitness(root: destination.storedProjectID, savedOwner: destination,
                generation: original.generation, connection: connection),
              next.savedRowID == original.savedRowID, next.savedCreation == original.savedCreation,
              let before = original.sessionIncarnation, let after = next.sessionIncarnation, after > before
        else { return nil }
        return next
    }

    /// - Input: exact generation and bounded read/write operation.
    /// - Output: work exclusively on its still prepared connection.
    /// - What: serialize with reset/reconnect, never retry against another DB.
    /// - Dependencies: existing lifecycle lock and prepared receipt.
    private func withComposerLaunchConnection<T>(_ generation: DatabaseStartupReadReceipt,
        _ operation: (Connection) throws -> T) throws -> T {
        try lifecycleLock.withLock {
            guard let connection = db, preparedReceipt(for: connection) == generation
            else { throw DatabaseError.notInitialized }
            let result = try operation(connection)
            guard preparedReceipt(for: connection) == generation else { throw DatabaseError.notInitialized }
            return result
        }
    }

    /// - Input: exact original project/session and the caller's current SQL transaction.
    /// - Output: exact physical row identities, no legacy aliases or archived owner.
    /// - What: active project stable ID and creation/row stamp plus saved session row stamp.
    /// - Dependencies: bounded SQLite indexed lookups and prepared generation.
    private func composerLaunchWitness(root: String, savedOwner: OrdinaryStoredHistoryOwner?,
        generation: DatabaseStartupReadReceipt, connection: Connection) throws -> ComposerLaunchStorageWitness? {
        var projectRow: Int64?, projectStable: Data?, projectCreation: Int64?
        if root != ChatSession.standaloneProjectKey {
            let stmt = try connection.prepare("""
                SELECT rowid,CAST(stable_id AS BLOB),created_at FROM main.projects
                WHERE id=? COLLATE BINARY AND path=? COLLATE BINARY AND archived_at IS NULL
                """, root, root)
            guard let row = try stmt.failableNext(), row.count == 3,
                  let rowID = row[0] as? Int64, let stable = row[1] as? Blob,
                  !stable.bytes.isEmpty, !stable.bytes.contains(0),
                  let created = row[2] as? Int64, try stmt.failableNext() == nil else { return nil }
            projectRow = rowID
            projectStable = Data(stable.bytes)
            projectCreation = created
        }
        var savedRow: Int64?, savedCreation: Int64?, incarnation: Int64?
        if let savedOwner {
            try RoutedSessionIncarnationSchema.verifyMetadata(on: connection)
            let stmt = try connection.prepare("""
                SELECT s.rowid,s.created_at,i.incarnation FROM main.sessions s
                JOIN main.routed_session_incarnation i ON i.session_id=CAST(s.id AS BLOB)
                WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY
                AND s.directory=? COLLATE BINARY AND s.is_archived=0 AND typeof(s.id)='text'
                """, savedOwner.sessionID, savedOwner.storedProjectID, savedOwner.storedDirectory)
            guard let row = try stmt.failableNext(), row.count == 3,
                  let rowID = row[0] as? Int64, let created = row[1] as? Int64,
                  let token = row[2] as? Int64, token > 0,
                  try stmt.failableNext() == nil else { return nil }
            savedRow = rowID
            savedCreation = created
            incarnation = token
        }
        return .init(manager: ObjectIdentifier(self), generation: generation, root: Data(root.utf8),
            projectRowID: projectRow, projectStableID: projectStable, projectCreation: projectCreation,
            savedOwner: savedOwner, savedRowID: savedRow, savedCreation: savedCreation, sessionIncarnation: incarnation)
    }
}

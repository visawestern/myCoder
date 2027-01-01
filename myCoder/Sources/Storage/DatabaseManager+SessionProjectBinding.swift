import Foundation
import SQLite
import MyCoderCore

/// Immutable physical ownership captured before any project selection.
package struct ProjectlessStoredBindingOwner: Sendable {
    package let scope: OrdinaryStoredHistoryScope
    fileprivate let witness: ComposerLaunchStorageWitness
}

extension DatabaseManager {
    package enum SessionProjectBinding: Equatable, Sendable {
        case bound
        case registeredAndBound
    }

    private enum SessionProjectBindingError: Error {
        case projectNotSaved
        case sessionNotSaved
        case routeNotSaved
        case ownerChanged
    }

    /// - Input: saved standalone chat and its exact directory before presenting a picker.
    /// - Output: original physical owner or a refusal; a replacement ID cannot inherit it.
    /// - What: capture existing prepared storage and session incarnation, never another selected chat.
    /// - Dependencies: ordinary owner read and composer storage witness.
    package func captureProjectlessBindingOwner(sessionID: String, directory: String) throws -> ProjectlessStoredBindingOwner {
        guard let generation = startupReadReceipt else { throw DatabaseError.notInitialized }
        let scope = try readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: directory,
            expectedGeneration: generation)
        guard scope.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        else { throw SessionProjectBindingError.ownerChanged }
        let witness = try captureComposerLaunchStorage(scope: scope, workspaceRoot: nil, expectedGeneration: generation)
        let result = ProjectlessStoredBindingOwner(scope: scope, witness: witness)
        guard try isProjectlessBindingOwnerCurrent(result) else { throw SessionProjectBindingError.ownerChanged }
        return result
    }

    /// - Input: original standalone ownership, not a current UI selection.
    /// - Output: whether the exact original physical chat and prepared storage still exist.
    /// - What: deny a same-ID recreation, archived chat, changed route or reset database.
    /// - Dependencies: lifecycleLock and same-connection owner verification.
    package func isProjectlessBindingOwnerCurrent(_ owner: ProjectlessStoredBindingOwner) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            try connection.transaction(.deferred) {
                current = try matchesProjectlessBindingOwner(owner, on: connection)
            }
            return current && localCommandStorageStamp(on: connection, expectedGeneration: owner.scope.storage.generation)
                == owner.scope.storage
        }
    }

    /// - Input: previously captured chat and selected canonical destination.
    /// - Output: registration/binding only after the original owner is atomically promoted.
    /// - What: retain history, model and session ID; do not register a project when the original owner vanished.
    /// - Dependencies: same transaction as the existing session/project/route update.
    package func bindOwnedProjectlessSessionToProject(_ owner: ProjectlessStoredBindingOwner,
        projectPath: String, projectName: String) throws -> SessionProjectBinding? {
        guard projectPath.hasPrefix("/"), projectPath != "/", !projectPath.utf8.contains(0),
              ChatSession.normalizedPath(projectPath).utf8.elementsEqual(projectPath.utf8) else { return nil }
        return try lifecycleLock.withLock {
            guard try registeredChatRoot(projectPath).utf8.elementsEqual(projectPath.utf8) else { return nil }
            return try bindSessionToProject(sessionId: owner.scope.owner.sessionID, projectId: projectPath,
                directory: projectPath, projectNameIfMissing: projectName,
                expectedStoredProjectID: ChatSession.standaloneProjectKey, ownedProjectless: owner)
        }
    }

    /// - Input: retained owner and current SQL transaction.
    /// - Output: exact physical original standalone root and top-level chat.
    /// - What: reject reused rowids/session IDs and changed connection before any mutation.
    /// - Dependencies: composer witness, schema stamp, exact SQLite keys.
    private func matchesProjectlessBindingOwner(_ owner: ProjectlessStoredBindingOwner, on connection: Connection) throws -> Bool {
        let original = owner.scope.owner
        guard original.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8),
              localCommandStorageStamp(on: connection, expectedGeneration: owner.scope.storage.generation) == owner.scope.storage,
              try matchesComposerLaunchStorage(owner.witness, owner: original, on: connection)
        else { return false }
        return try connection.scalar("""
            SELECT count(*) FROM main.sessions WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY
              AND directory=? COLLATE BINARY AND is_archived=0 AND parent_session_id IS NULL AND subagent_status IS NULL
            """, original.sessionID, original.storedProjectID, original.storedDirectory) as? Int64 == 1
    }

    /// - Input: session identifier, project and directory; optional new-project name and expected stored owner.
    /// - Output: a committed binding, or nil when the chat or expected owner no longer matches.
    /// - What: checks ownership, registers, rebinds and routes in one transaction on the same SQLite connection.
    /// - Dependencies: SQLite.Connection, prepareBindingProject, sessions, sessionRoutes.
    package func bindSessionToProject(sessionId id: String, projectId: String, directory: String,
                                      projectNameIfMissing: String? = nil,
                                      expectedStoredProjectID: String? = nil,
                                      ownedProjectless: ProjectlessStoredBindingOwner? = nil) throws -> SessionProjectBinding? {
        guard let connection = db else { throw DatabaseError.notInitialized }
        let now = Int64(Date().timeIntervalSince1970)
        var session = sessions.filter(sessionId == id)
        if let expectedStoredProjectID {
            session = session.filter(sessionProjectId == expectedStoredProjectID)
        }
        var binding: SessionProjectBinding?
        try connection.transaction(.immediate) {
            guard try connection.pluck(session.select(sessionId)) != nil else { return }
            var originalRow: Int64?
            if let owner = ownedProjectless {
                guard owner.scope.owner.sessionID.utf8.elementsEqual(id.utf8),
                      try matchesProjectlessBindingOwner(owner, on: connection),
                      let row = try connection.scalar("SELECT rowid FROM main.sessions WHERE id=? COLLATE BINARY", id) as? Int64
                else { return }
                originalRow = row
            }
            let registered = try prepareBindingProject(
                on: connection, id: projectId, name: projectNameIfMissing, timestamp: now
            )
            if let owner = ownedProjectless {
                guard try matchesProjectlessBindingOwner(owner, on: connection),
                      try connection.scalar("SELECT count(*) FROM main.projects WHERE id=? COLLATE BINARY AND path=? COLLATE BINARY AND archived_at IS NULL",
                        projectId, directory) as? Int64 == 1 else { throw SessionProjectBindingError.ownerChanged }
            }
            let updated = try connection.run(session.update(
                sessionProjectId <- projectId,
                sessionDirectory <- directory,
                sessionUpdatedAt <- now
            ))
            guard updated == 1 else { throw SessionProjectBindingError.sessionNotSaved }
            // Preserve the original route identity when only revisiting it.
            try connection.run("""
                INSERT INTO main.session_routes(session_id,project_path,updated_at) VALUES(?,?,?)
                ON CONFLICT(session_id) DO UPDATE SET project_path=excluded.project_path,updated_at=excluded.updated_at
                """, id, projectId, now)
            guard connection.changes == 1 else { throw SessionProjectBindingError.routeNotSaved }
            if let owner = ownedProjectless {
                guard let originalRow,
                      localCommandStorageStamp(on: connection, expectedGeneration: owner.scope.storage.generation) == owner.scope.storage,
                      try connection.scalar("""
                          SELECT count(*) FROM main.sessions s JOIN main.session_routes r ON r.session_id=s.id COLLATE BINARY
                          JOIN main.projects p ON p.id=s.project_id COLLATE BINARY
                          WHERE s.id=? COLLATE BINARY AND s.rowid=? AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY
                            AND r.project_path=? COLLATE BINARY AND p.path=? COLLATE BINARY AND p.archived_at IS NULL
                            AND s.is_archived=0 AND s.parent_session_id IS NULL AND s.subagent_status IS NULL
                          """, id, originalRow, projectId, directory, projectId, directory) as? Int64 == 1
                else { throw SessionProjectBindingError.ownerChanged }
            }
            binding = registered ? .registeredAndBound : .bound
        }
        return binding
    }

    /// - Input: the binding transaction's connection, canonical project path, optional name and timestamp.
    /// - Output: true only for a new project row.
    /// - What: inserts a missing project or records its last opening without replacing metadata.
    /// - Dependencies: SQLite.Connection, projects, SessionProjectBindingError.
    private func prepareBindingProject(on connection: Connection, id: String,
                                        name: String?, timestamp: Int64) throws -> Bool {
        guard let name else { return false }
        let target = projects.filter(projectId == id)
        if let existing = try connection.pluck(target) {
            guard existing[projectPath] == id else { throw SessionProjectBindingError.projectNotSaved }
            let updated = try connection.run(target.update(projectLastOpenedAt <- timestamp))
            guard updated == 1 else { throw SessionProjectBindingError.projectNotSaved }
            return false
        }
        try connection.run(projects.insert(
            projectId <- id, projectName <- name, projectPath <- id,
            projectCreatedAt <- timestamp, projectLastOpenedAt <- timestamp,
            projectIsPinned <- false, projectStableId <- UUID().uuidString
        ))
        guard connection.changes == 1 else { throw SessionProjectBindingError.projectNotSaved }
        return true
    }
}

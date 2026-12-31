import Foundation
import SQLite

extension DatabaseManager {
    package enum SessionProjectBinding: Equatable, Sendable {
        case bound
        case registeredAndBound
    }

    private enum SessionProjectBindingError: Error {
        case projectNotSaved
        case sessionNotSaved
        case routeNotSaved
    }

    /// - Input: session identifier, project and directory; optional new-project name and expected stored owner.
    /// - Output: a committed binding, or nil when the chat or expected owner no longer matches.
    /// - What: checks ownership, registers, rebinds and routes in one transaction on the same SQLite connection.
    /// - Dependencies: SQLite.Connection, prepareBindingProject, sessions, sessionRoutes.
    package func bindSessionToProject(sessionId id: String, projectId: String, directory: String,
                                      projectNameIfMissing: String? = nil,
                                      expectedStoredProjectID: String? = nil) throws -> SessionProjectBinding? {
        guard let connection = db else { throw DatabaseError.notInitialized }
        let now = Int64(Date().timeIntervalSince1970)
        var session = sessions.filter(sessionId == id)
        if let expectedStoredProjectID {
            session = session.filter(sessionProjectId == expectedStoredProjectID)
        }
        var binding: SessionProjectBinding?
        try connection.transaction(.immediate) {
            guard try connection.pluck(session.select(sessionId)) != nil else { return }
            let registered = try prepareBindingProject(
                on: connection, id: projectId, name: projectNameIfMissing, timestamp: now
            )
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

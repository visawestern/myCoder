import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    // MARK: - Session Operations
    
    /// - Input: id, проект, заголовок, каталог, ветка, режим, модель/провайдер, родитель, статус.
    /// - Output: нет.
    /// - What: вставляет запись сессии.
    /// - Dependencies: `db`, `sessions`.
    package func insertSession(
        id: String,
        projectId: String,
        title: String,
        directory: String,
        branch: String? = nil,
        agentMode: String = "build",
        modelId: String? = nil,
        providerId: String? = nil,
        parentSessionId: String? = nil,
        subagentStatus: String? = nil
    ) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        
        let now = Int64(Date().timeIntervalSince1970)
        do {
            try db.run(sessions.insert(
                sessionId <- id,
                sessionProjectId <- projectId,
                sessionTitle <- title,
                sessionCreatedAt <- now,
                sessionUpdatedAt <- now,
                sessionDirectory <- directory,
                sessionBranch <- branch,
                sessionAgentMode <- agentMode,
                sessionModelId <- modelId,
                sessionProviderId <- providerId,
                sessionParentId <- parentSessionId,
                sessionSubagentStatus <- subagentStatus
            ))
        } catch let Result.error(_, code, _) where code == 19 {
            throw DatabaseError.duplicateEntry
        }
    }

    /// Persist a session's goal (plan Раздел 5 Блок 1 п.10). nil clears it.
    /// - Input: `id` — String, `goal` — String?
    /// - Output: нет
    /// - What: Persist a session's goal (plan Раздел 5 Блок 1 п.10). nil clears it.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func setSessionGoal(sessionId id: String, goal: String?) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.run(sessions.filter(sessionId == id).update(sessionGoal <- goal))
    }

    /// Persist the model and provider a standalone chat uses.
    @discardableResult
    /// - Input: `id` — String, `modelId` — String?, `providerId` — String?
    /// - Output: Int
    /// - What: Persist the model and provider a standalone chat uses.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func updateSessionModel(sessionId id: String, modelId: String?, providerId: String?) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.run(sessions.filter(sessionId == id).update(
            sessionModelId <- modelId,
            sessionProviderId <- providerId
        ))
    }

    private enum SessionProjectBindingError: Error {
        case routeNotSaved
    }

    /// - Input: session identifier, project and working directory.
    /// - Output: true only when the session and the route both commit.
    /// - What: rebinds an existing session without leaving a partial or orphan route.
    /// - Dependencies: SQLite.Connection, sessions, sessionRoutes.
    package func bindSessionToProject(sessionId id: String, projectId: String, directory: String) throws -> Bool {
        guard let connection = db else { throw DatabaseError.notInitialized }
        let now = Int64(Date().timeIntervalSince1970)
        var bound = false
        try connection.transaction(.immediate) {
            let updated = try connection.run(sessions.filter(sessionId == id).update(
                sessionProjectId <- projectId,
                sessionDirectory <- directory,
                sessionUpdatedAt <- now
            ))
            guard updated == 1 else { return }
            try connection.run(sessionRoutes.insert(or: .replace,
                sessionRouteSessionId <- id,
                sessionRouteProjectPath <- projectId,
                sessionRouteUpdatedAt <- now
            ))
            guard connection.changes == 1 else { throw SessionProjectBindingError.routeNotSaved }
            bound = true
        }
        return bound
    }

    /// Rename a session in the global (standalone) store.
    /// Rename a session. Returns the number of rows updated so the caller can
    /// detect a stale id instead of reporting success for a silent no-op.
    @discardableResult
    /// - Input: `id` — String, `title` — String
    /// - Output: Int
    /// - What: Rename a session in the global (standalone) store. Rename a session. Returns the number of rows updated so the caller can detect a stale id instead of reporting success for a silent no-op.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func updateSessionTitle(sessionId id: String, title: String) throws -> Int {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.run(sessions.filter(sessionId == id).update(
            sessionTitle <- title,
            sessionUpdatedAt <- Int64(Date().timeIntervalSince1970)
        ))
    }

    /// True when this store owns the given session id. Used to drop sidebar
    /// rows that survived after their chat was deleted.
    /// - Input: `id` — String
    /// - Output: Bool
    /// - What: True when this store owns the given session id. Used to drop sidebar rows that survived after their chat was deleted.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func hasSession(id: String) throws -> Bool {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.pluck(sessions.filter(sessionId == id)) != nil
    }

    /// Каталог сессии по её номеру — нужен откату, чтобы найти проектные
    /// undo-записи и снапшоты даже для чата, который сейчас не выбран.
    /// - Input: `id` — String
    /// - Output: String?
    /// - What: Каталог сессии по её номеру — нужен откату, чтобы найти проектные undo-записи и снапшоты даже для чата, который сейчас не выбран.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func getSessionDirectory(sessionId id: String) throws -> String? {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard let row = try db.pluck(sessions.filter(sessionId == id)) else { return nil }
        return row[sessionDirectory]
    }

    /// Read a session's persisted goal.
    /// - Input: `id` — String
    /// - Output: String?
    /// - What: Read a session's persisted goal.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func getSessionGoal(sessionId id: String) throws -> String? {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard let row = try db.pluck(sessions.filter(sessionId == id)) else { return nil }
        return row[sessionGoal]
    }

    /// - Input: `id` — сессия; `modeRaw` — `ContextMode.rawValue` или nil (наследовать глобальный).
    /// - Output: нет — колонка `context_mode` обновлена.
    /// - What: режим контекста хранится на каждый чат отдельно (миграция v9);
    ///   отсутствие строки сессии — no-op, как у goal.
    /// - Dependencies: колонка `context_mode` (v9).
    package func setSessionContextMode(sessionId id: String, modeRaw: String?) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.run(sessions.filter(sessionId == id).update(sessionContextMode <- modeRaw))
    }

    /// - Input: `id` — сессия.
    /// - Output: сохранённый rawValue режима или nil (нет строки/значения).
    /// - What: чтение для восстановления режима чата при его выборе.
    /// - Dependencies: колонка `context_mode` (v9).
    package func getSessionContextMode(sessionId id: String) throws -> String? {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard let row = try db.pluck(sessions.filter(sessionId == id)) else { return nil }
        return row[sessionContextMode]
    }
    
    /// Persist a session's draft text. nil clears it.
    /// Update-only (F-R5-10): строка сессии создаётся при создании сессии,
    /// а draft-insert воскрешал удалённые сессии ghost-строками с пустой
    /// привязкой и мог затереть настоящую строку в гонке создания.
    /// Отсутствующая строка — no-op (писатель повторит на следующем изменении).
    /// - Input: `id` — String, `text` — String?
    /// - Output: нет
    /// - What: Persist a session's draft text. nil clears it. Update-only (F-R5-10): строка сессии создаётся при создании сессии, а draft-insert воскрешал удалённые сессии ghost-строками с пустой привязкой и мог затереть настоящую строку в гонке создания. Отсутствующая строка — no-op (писатель повторит на следующем изменении).
    /// - Dependencies: `DatabaseError.notInitialized`
    package func setSessionDraftText(sessionId id: String, text: String?) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.run(sessions.filter(sessionId == id).update(sessionDraftText <- text))
    }
    
    /// Read a session's persisted draft text.
    /// - Input: `id` — String
    /// - Output: String?
    /// - What: Read a session's persisted draft text.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func getSessionDraftText(sessionId id: String) throws -> String? {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard let row = try db.pluck(sessions.filter(sessionId == id)) else { return nil }
        return row[sessionDraftText]
    }

    /// - Input: `id` — сессия; `text` — текст черновика (nil очищает);
    ///   `attachmentsJSON` — JSON вложений от `ChatDraftPayload` (nil очищает).
    /// - Output: true, если обе колонки существующей строки обновлены (атомарно).
    /// - What: Update-only (F-R5-10): отсутствующая строка не создаётся; false
    ///   позволяет писателю отличить этот случай от подтверждённой записи.
    /// - Dependencies: колонки `draft_text` (v3) и `draft_attachments` (v8).
    @discardableResult
    package func setSessionDraft(sessionId id: String, text: String?, attachmentsJSON: String?) throws -> Bool {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.run(sessions.filter(sessionId == id).update(
            sessionDraftText <- text,
            sessionDraftAttachments <- attachmentsJSON)) == 1
    }

    /// - Input: `id` — сессия.
    /// - Output: `(text, attachmentsJSON)` сохранённого черновика; оба nil,
    ///   если строки или черновика нет.
    /// - What: читает две колонки одной выборкой.
    /// - Dependencies: колонки `draft_text` (v3) и `draft_attachments` (v8).
    package func getSessionDraft(sessionId id: String) throws -> (text: String?, attachmentsJSON: String?) {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard let row = try db.pluck(sessions.filter(sessionId == id)) else { return (nil, nil) }
        return (row[sessionDraftText], row[sessionDraftAttachments])
    }
    
    /// - Input: id проекта, флаг архивных.
    /// - Output: записи сессий проекта.
    /// - What: фильтрует по проекту и при необходимости исключает архивные.
    /// - Dependencies: `db`, `sessions`.
    package func getSessionsByProject(projectId: String, includeArchived: Bool = false) throws -> [SessionRecord] {
        guard let db = db else { throw DatabaseError.notInitialized }
        
        var query = sessions.filter(sessionProjectId == projectId)
        if !includeArchived {
            query = query.filter(sessionIsArchived == false)
        }
        query = query.order(sessionUpdatedAt.desc)
        
        var results: [SessionRecord] = []
        for row in try SQLiteSafeQuery.rows(db.prepareRowIterator(query)) {
            results.append(SessionRecord(
                id: row[sessionId],
                projectId: row[sessionProjectId],
                title: row[sessionTitle],
                createdAt: Date(timeIntervalSince1970: TimeInterval(row[sessionCreatedAt])),
                updatedAt: Date(timeIntervalSince1970: TimeInterval(row[sessionUpdatedAt])),
                directory: row[sessionDirectory],
                branch: row[sessionBranch],
                agentMode: row[sessionAgentMode],
                isArchived: row[sessionIsArchived],
                tokensUsed: Int(row[sessionTokensUsed]),
                costUsd: row[sessionCostUsd],
                draftText: row[sessionDraftText],
                modelId: row[sessionModelId],
                providerId: row[sessionProviderId],
                parentSessionId: row[sessionParentId],
                subagentStatus: row[sessionSubagentStatus],
                contextMode: row[sessionContextMode]
            ))
        }
        return results
    }
    
    /// Returns every session across every project, regardless of `project_id`.
    /// - Input: нет
    /// - Output: [SessionRecord]
    /// - What: Returns every session across every project, regardless of `project_id`.
    /// - Dependencies: `SessionRecord`, `DatabaseError.notInitialized`, `SQLiteSafeQuery.rows`, `TimeInterval`
    package func getAllSessionsAcrossProjects() throws -> [SessionRecord] {
        guard let db = db else { throw DatabaseError.notInitialized }

        var results: [SessionRecord] = []
        for row in try SQLiteSafeQuery.rows(db.prepareRowIterator(sessions.order(sessionUpdatedAt.desc))) {
            results.append(SessionRecord(
                id: row[sessionId],
                projectId: row[sessionProjectId],
                title: row[sessionTitle],
                createdAt: Date(timeIntervalSince1970: TimeInterval(row[sessionCreatedAt])),
                updatedAt: Date(timeIntervalSince1970: TimeInterval(row[sessionUpdatedAt])),
                directory: row[sessionDirectory],
                branch: row[sessionBranch],
                agentMode: row[sessionAgentMode],
                isArchived: row[sessionIsArchived],
                tokensUsed: Int(row[sessionTokensUsed]),
                costUsd: row[sessionCostUsd],
                draftText: row[sessionDraftText],
                modelId: row[sessionModelId],
                providerId: row[sessionProviderId],
                parentSessionId: row[sessionParentId],
                subagentStatus: row[sessionSubagentStatus],
                contextMode: row[sessionContextMode]
            ))
        }
        return results
    }

    /// Sub-agent chats spawned by `parentId` inside the global store,
    /// ordered oldest-first so the panel reads like a transcript.
    /// - Input: `parentId` — String
    /// - Output: [SessionRecord]
    /// - What: Sub-agent chats spawned by `parentId` inside the global store, ordered oldest-first so the panel reads like a transcript.
    /// - Dependencies: `SessionRecord`, `DatabaseError.notInitialized`, `SQLiteSafeQuery.rows`, `TimeInterval`
    package func childSessions(parentId: String) throws -> [SessionRecord] {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try SQLiteSafeQuery.rows(
            db.prepareRowIterator(sessions.filter(sessionParentId == parentId).order(sessionCreatedAt.asc))
        ).map { row in
            SessionRecord(
                id: row[sessionId],
                projectId: row[sessionProjectId],
                title: row[sessionTitle],
                createdAt: Date(timeIntervalSince1970: TimeInterval(row[sessionCreatedAt])),
                updatedAt: Date(timeIntervalSince1970: TimeInterval(row[sessionUpdatedAt])),
                directory: row[sessionDirectory],
                branch: row[sessionBranch],
                agentMode: row[sessionAgentMode],
                isArchived: row[sessionIsArchived],
                tokensUsed: Int(row[sessionTokensUsed]),
                costUsd: row[sessionCostUsd],
                draftText: row[sessionDraftText],
                modelId: row[sessionModelId],
                providerId: row[sessionProviderId],
                parentSessionId: row[sessionParentId],
                subagentStatus: row[sessionSubagentStatus],
                contextMode: row[sessionContextMode]
            )
        }
    }

    /// Persist the chat's plan steps (JSON snapshot of `TaskStep`s).
    ///
    /// Вход: `id` — чат; `stepsJSON` — снимок из
    /// `SessionStepsPersistenceLogic.encode`, nil очищает колонку.
    /// Выход: нет. Зависимости: колонка `sessions.metadata`.
    /// - Input: `id` — String, `stepsJSON` — String?
    /// - Output: нет
    /// - What: Persist the chat's plan steps (JSON snapshot of `TaskStep`s).
    /// - Dependencies: `DatabaseError.notInitialized`
    package func setSessionSteps(sessionId id: String, stepsJSON: String?) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.run(sessions.filter(sessionId == id).update(sessionMetadata <- stepsJSON))
    }

    /// Read the chat's persisted plan steps.
    ///
    /// Вход: `id` — чат. Выход: JSON-снимок или nil.
    /// Зависимости: колонка `sessions.metadata`.
    /// - Input: `id` — String
    /// - Output: String?
    /// - What: Read the chat's persisted plan steps.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func getSessionSteps(sessionId id: String) throws -> String? {
        guard let db = db else { throw DatabaseError.notInitialized }
        return try db.pluck(sessions.filter(sessionId == id).select(sessionMetadata))?[sessionMetadata]
    }

    /// Persist a sub-agent lifecycle status ("running" | "done" | "failed").
    /// - Input: `id` — String, `status` — String?
    /// - Output: нет
    /// - What: Persist a sub-agent lifecycle status ("running" | "done" | "failed").
    /// - Dependencies: `DatabaseError.notInitialized`
    package func setSubagentStatus(sessionId id: String, status: String?) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.run(sessions.filter(sessionId == id).update(sessionSubagentStatus <- status))
    }

    /// - Input: `id`.
    /// - Output: нет.
    /// - What: пишет текущее время в sessionUpdatedAt.
    /// - Dependencies: `db`, `sessions`.
    package func updateSessionTimestamp(id: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        
        let session = sessions.filter(sessionId == id)
        let now = Int64(Date().timeIntervalSince1970)
        try db.run(session.update(sessionUpdatedAt <- now))
    }
    
    /// - Input: `id`.
    /// - Output: нет.
    /// - What: ставит sessionIsArchived = true.
    /// - Dependencies: `db`, `sessions`.
    package func archiveSession(id: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        
        let session = sessions.filter(sessionId == id)
        try db.run(session.update(sessionIsArchived <- true))
    }
    
    // MARK: - Session Routes
    
    /// Persist the "session id -> owning project path" mapping so the route
    /// survives app restarts (the in-memory map does not).
    /// - Input: `sessionId` — String, `projectPath` — String
    /// - Output: нет
    /// - What: Persist the "session id -> owning project path" mapping so the route survives app restarts (the in-memory map does not).
    /// - Dependencies: `DatabaseError.notInitialized`
    package func setSessionRoute(sessionId: String, projectPath: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        let now = Int64(Date().timeIntervalSince1970)
        try db.run(sessionRoutes.insert(or: .replace,
            sessionRouteSessionId <- sessionId,
            sessionRouteProjectPath <- projectPath,
            sessionRouteUpdatedAt <- now
        ))
    }
    
    /// Stored route for a session, or nil when the session was never routed
    /// to a project database.
    /// - Input: `sessionId` — String
    /// - Output: String?
    /// - What: Stored route for a session, or nil when the session was never routed to a project database.
    /// - Dependencies: `DatabaseError.notInitialized`
    package func sessionRoute(sessionId: String) throws -> String? {
        guard let db = db else { throw DatabaseError.notInitialized }
        guard let row = try db.pluck(sessionRoutes.filter(sessionRouteSessionId == sessionId)) else {
            return nil
        }
        let path: String = row[sessionRouteProjectPath]
        return path.isEmpty ? nil : path
    }

    /// Drop the stored route of a session (the session was deleted or moved
    /// to another project).
    /// - Input: `sessionId` — String
    /// - Output: нет
    /// - What: Drop the stored route of a session (the session was deleted or moved to another project).
    /// - Dependencies: `DatabaseError.notInitialized`
    package func deleteSessionRoute(sessionId: String) throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.run(sessionRoutes.filter(sessionRouteSessionId == sessionId).delete())
    }
}

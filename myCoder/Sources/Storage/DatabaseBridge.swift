import Foundation
import MyCoderCore
import Combine
import SQLite

/// Bridge-слой для интеграции DatabaseManager с существующим AppState
/// Автоматическая синхронизация между памятью и БД
///
/// Потокобезопасность: мост — тонкая обёртка над менеджером SQLite и
/// используется из разных потоков (главный актор приложения, фоновые задачи
/// сабагентов, HTTP-хендлеры API-сервера). Своего изменяемого состояния у него
/// нет: все поля `let` и `Sendable`, поэтому соответствие `Sendable` проверяет
/// компилятор. Исключение `@unchecked` живёт там, где лежит не-`Sendable`
/// состояние, — в `DatabaseManager` (книга, п. 4.2).
/// Тест: `StorageTests/DatabaseBridgeConcurrencyTests`.
package final class DatabaseBridge: ObservableObject, Sendable {
    /// Общий экземпляр процесса (книга, п. 3.4): мост к единственному файлу
    /// `mycoder.db`, своего изменяемого состояния нет. Тест передаёт свой мост в
    /// `AppState(databaseBridge:)`.
    package static let shared = DatabaseBridge()
    
    package let db: DatabaseManager
    /// Ключи провайдеров (UserDefaults); видно в модуле для `DatabaseBridge+Keys`.
    let apiKeyStore: ProviderAPIKeyStore

    /// Эффективный home per-project БД: переданный при создании моста или
    /// стандартный home менеджера (реальный в приложении, изолированный
    /// в тестах). Параллельные тесты больше не меняют общую область:
    /// путь неизменяем и принадлежит экземпляру (аудит 2026-12-09).
    package let projectHomeDirectory: URL

    // MARK: - Session Management
    
    /// Chats of a project, read from the program database (`~/.mycoder/
    /// mycoder.db`) only. The project folder is never a chat store and is
    /// never read for chats (user directive 2026-10-29: chats must live only
    /// in the program database).
    /// - Input: projectId
    /// - Output: top-level chats
    /// - What: program DB only, sub-agent children filtered out
    /// - Dependencies: DatabaseManager.getSessionsByProject, chatSession
    package func loadSessions(projectId: String) -> [ChatSession] {
        do {
            let normalizedProjectPath = try db.registeredChatRoot(projectId)
            guard !normalizedProjectPath.isEmpty else { return [] }
            let records = try db.getSessionsByProject(
                projectId: normalizedProjectPath,
                includeArchived: false
            )
            return records.filter { $0.parentSessionId == nil }.map { record in
                chatSession(from: record, includeGoal: true)
            }
        } catch {
           AppLog.append("❌ Failed to load sessions from the program database: \(error)")
            return []
        }
    }

    /// Каталог чата по номеру сессии. Нужен откату: чат может быть не
    /// выбран в интерфейсе, поэтому проект нельзя брать из сайдбара.
    /// - Input: sessionID
    /// - Output: directory or nil
    /// - What: looks the chat up by id
    /// - Dependencies: DatabaseManager.getSessionDirectory
    package func sessionDirectory(forSessionID sessionID: String) -> String? {
        AppLog.attempt("Read chat directory \(sessionID)") {
            try db.getSessionDirectory(sessionId: sessionID)
        } ?? nil
    }

    /// Create a sub-agent chat owned by `parentID` in the program database.
    /// The child is marked "running" and is excluded from the sidebar by the
    /// parent filter — it surfaces in the right panel instead.
    /// - Input: id родительского чата, ключ проекта, каталог и заголовок.
    /// - Output: новый чат сабагента со статусом running; ошибка вставки идёт в лог.
    /// - What: создаёт строку чата-ребёнка в базе программы.
    /// - Dependencies: `DatabaseManager.insertSession`, `ChatSession`.
    package func createSubagentSession(
        parentSessionID: String,
        projectKey: String,
        directory: String,
        title: String
    ) -> ChatSession {
        let isStandalone = projectKey == ChatSession.standaloneProjectKey
        let child = ChatSession(
            title: title,
            directory: isStandalone ? ChatSession.standaloneProjectKey : directory,
            parentSessionID: parentSessionID,
            subagentStatus: "running" /* SubagentRunner.statusRunning */
        )
        do {
            try db.insertSession(
                id: child.id,
                projectId: isStandalone ? ChatSession.standaloneProjectKey : try db.registeredChatRoot(projectKey),
                title: child.title,
                directory: child.directory,
                parentSessionId: parentSessionID,
                subagentStatus: "running" /* SubagentRunner.statusRunning */
            )
        } catch {
           AppLog.append("❌ Failed to create sub-agent session: \(error)")
        }
        return child
    }

    /// Lifecycle status update for a sub-agent chat.
    /// - Input: id сессии и новый статус (nil — снять).
    /// - Output: нет.
    /// - What: пишет статус в БД; ошибка идёт в лог, а не исчезает.
    /// - Dependencies: `DatabaseManager.setSubagentStatus`, `AppLog`.
    package func setSubagentStatus(sessionID: String, status: String?) {
        do {
            try db.setSubagentStatus(sessionId: sessionID, status: status)
        } catch {
            AppLog.append("❌ Failed to persist subagent status: \(error)")
        }
    }

    // MARK: - Expected tasks (orchestrator intake)

    /// - Input: задача оркестратора.
    /// - Output: нет.
    /// - What: сохраняет задачу; ошибка идёт в лог.
    /// - Dependencies: `DatabaseManager.insertExpectedTask`, `AppLog`.
    package func insertExpectedTask(_ task: ExpectedTask) {
        do {
            try db.insertExpectedTask(task)
        } catch {
            AppLog.reportFailure("Insert expected task \(task.id)", error: error)
        }
    }

    /// - Input: задача оркестратора.
    /// - Output: нет.
    /// - What: обновляет задачу; ошибка идёт в лог.
    /// - Dependencies: `DatabaseManager.updateExpectedTask`, `AppLog`.
    package func updateExpectedTask(_ task: ExpectedTask) {
        do {
            try db.updateExpectedTask(task)
        } catch {
            AppLog.append("❌ Failed to update expected task: \(error)")
        }
    }

    /// - Input: id задачи.
    /// - Output: нет.
    /// - What: удаляет задачу; ошибка идёт в лог.
    /// - Dependencies: `DatabaseManager.deleteExpectedTask`, `AppLog`.
    package func deleteExpectedTask(id: UUID) {
        do {
            try db.deleteExpectedTask(id: id)
        } catch {
            AppLog.append("❌ Failed to delete expected task: \(error)")
        }
    }

    /// - Input: id чата.
    /// - Output: ожидаемые задачи чата или пустой список при ошибке.
    /// - What: чтение из базы программы.
    /// - Dependencies: `DatabaseManager.expectedTasks`, `AppLog.attempt`.
    package func expectedTasks(sessionId: String) -> [ExpectedTask] {
        AppLog.attempt("Load expected tasks of \(sessionId)") {
            try db.expectedTasks(sessionId: sessionId)
        } ?? []
    }

    /// - Input: нет.
    /// - Output: ожидаемые задачи всех чатов или пустой список при ошибке.
    /// - What: чтение из базы программы.
    /// - Dependencies: `DatabaseManager.allExpectedTasks`, `AppLog.attempt`.
    package func allExpectedTasks() -> [ExpectedTask] {
        AppLog.attempt("Load all expected tasks") { try db.allExpectedTasks() } ?? []
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: помечает незавершённые задачи прерванными при старте; ошибка
    ///   идёт в лог.
    /// - Dependencies: `DatabaseManager.markInFlightExpectedTasksInterrupted`,
    ///   `AppLog`.
    package func markInFlightExpectedTasksInterrupted() {
        do {
            try db.markInFlightExpectedTasksInterrupted()
        } catch {
            AppLog.append("❌ Failed to mark interrupted expected tasks: \(error)")
        }
    }

    /// Sub-agent chats of `parentID` from the program database.
    /// - Input: id родителя и ключ проекта.
    /// - Output: чаты сабагентов этого родителя.
    /// - What: переводит строки базы в `ChatSession`.
    /// - Dependencies: `DatabaseManager.childSessions`.
    package func loadChildSessions(parentID: String, projectKey: String) -> [ChatSession] {
        let records = AppLog.attempt("Load sub-agent chats of \(parentID)") {
            try db.childSessions(parentId: parentID)
        } ?? []
        return records.map { record in
            ChatSession(
                id: record.id,
                title: record.title,
                createdAt: record.createdAt,
                updatedAt: record.updatedAt,
                directory: record.directory,
                branch: record.branch,
                gitSummary: nil,
                sessionGoal: nil,
                modelID: record.modelId,
                providerID: record.providerId,
                parentSessionID: record.parentSessionId,
                subagentStatus: record.subagentStatus, contextModeRaw: record.contextMode
            )
        }
    }

    /// Load persisted standalone chats (no workspace) from the global
    /// database (audit 2026-09-08). Messages for these sessions already
    /// route through the global store (`isTemporarySession`), so loading the
    /// session rows is enough to restore them across restarts.
    /// - Input: нет.
    /// - Output: неархивные чаты без проекта, кроме сабагентов.
    /// - What: восстанавливает такие чаты после перезапуска.
    /// - Dependencies: `DatabaseManager.getAllSessionsAcrossProjects`, `chatSession(from:)`.
    package func loadStandaloneSessions() -> [ChatSession] {
        let records = AppLog.attempt("Load standalone chats") {
            try db.getAllSessionsAcrossProjects()
        } ?? []
        return records
            .filter { $0.projectId == ChatSession.standaloneProjectKey && !$0.isArchived && $0.parentSessionId == nil }
            .map { record in
                chatSession(from: record, includeGoal: false,
                            directoryOverride: ChatSession.standaloneProjectKey)
            }
    }
    
    /// Create a new chat row in the program database (upsert semantics: an
    /// existing id keeps its row and only the mutable metadata is refreshed).
    /// Project chats are keyed by the normalized project path, standalone
    /// chats by the reserved `standalone` key. No project folder is written.
    /// - Input: id, проект, заголовок, каталог, ветка, режим агента, модель и провайдер.
    /// - Output: нет; ошибка базы идёт в лог.
    /// - What: вставляет строку чата; у существующего id обновляет заголовок и модель.
    /// - Dependencies: `DatabaseManager.insertSession`, `updateSessionTitle`, `updateSessionModel`.
    package func createSession(
        id: String,
        projectId: String,
        title: String,
        directory: String,
        branch: String? = nil,
        agentMode: String = "build",
        modelId: String? = nil,
        providerId: String? = nil
    ) {
        let isStandalone = projectId == ChatSession.standaloneProjectKey
        do {
            let owner = isStandalone ? ChatSession.standaloneProjectKey : try db.registeredChatRoot(projectId)
            var root = directory
            if DatabaseManager.systemAlias(of: directory)?.utf8.elementsEqual(owner.utf8) == true,
               try db.registeredChatRoot(directory).utf8.elementsEqual(owner.utf8) {
                root = owner
            }
            try db.insertSession(
                id: id,
                projectId: owner,
                title: title,
                directory: root,
                branch: branch,
                agentMode: agentMode,
                modelId: modelId,
                providerId: providerId
            )
        } catch DatabaseError.duplicateEntry {
            // Already present: keep the row, refresh the metadata the caller
            // passed. `createSession` is called again when a remote session is
            // mirrored locally, so duplicate must stay a no-op instead of an
            // error.
            // Два независимых обновления: сбой одного не отменяет второй.
            do {
                try db.updateSessionTitle(sessionId: id, title: title)
            } catch {
                AppLog.append("❌ Failed to refresh mirrored session title: \(error)")
            }
            do {
                try db.updateSessionModel(sessionId: id, modelId: modelId, providerId: providerId)
            } catch {
                AppLog.append("❌ Failed to refresh mirrored session model: \(error)")
            }
        } catch {
           AppLog.append("❌ Failed to create session: \(error)")
        }
    }
    
    /// Persist the chat's plan steps so they survive an app restart.
    ///
    /// - Input: `id` — чат; `steps` — шаги правой панели.
    /// - Output: нет; ошибка базы логируется, чат продолжает работать.
    /// - What: кодирует шаги в JSON и пишет в строку чата.
    /// - Dependencies: `DatabaseManager.setSessionSteps`,
    ///   `SessionStepsPersistenceLogic.encode`.
    package func setSessionSteps(sessionId id: String, steps: [TaskStep]) {
        do {
            try db.setSessionSteps(
                sessionId: id,
                stepsJSON: SessionStepsPersistenceLogic.encode(steps)
            )
        } catch {
           AppLog.append("❌ Failed to persist session steps: \(error)")
        }
    }

    /// Read the chat's persisted plan steps.
    ///
    /// - Input: `sessionID` — чат.
    /// - Output: шаги или пустой список.
    /// - What: читает JSON шагов из строки чата и декодирует его.
    /// - Dependencies: `DatabaseManager.getSessionSteps`,
    ///   `SessionStepsPersistenceLogic.decode`.
    package func sessionSteps(forSessionID sessionID: String) -> [TaskStep] {
        SessionStepsPersistenceLogic.decode(
            AppLog.attempt("Read plan steps of \(sessionID)") {
                try db.getSessionSteps(sessionId: sessionID)
            } ?? nil
        )
    }

    /// Persist a session goal in the program database.
    /// - Input: id чата и цель (nil — снять).
    /// - Output: нет; ошибка базы идёт в лог.
    /// - What: сохраняет цель чата.
    /// - Dependencies: `DatabaseManager.setSessionGoal`.
    package func setSessionGoal(sessionId id: String, goal: String?) {
        do {
            try db.setSessionGoal(sessionId: id, goal: goal)
        } catch {
           AppLog.append("❌ Failed to persist session goal: \(error)")
        }
    }

    /// Persist the model and provider a chat uses.
    /// Returns true only when a row actually changed.
    /// - Input: id чата, модель и провайдер.
    /// - Output: true, если строка изменилась.
    /// - What: сохраняет выбор модели чата.
    /// - Dependencies: `DatabaseManager.updateSessionModel`.
    @discardableResult
    package func setSessionModel(sessionId id: String, modelID: String?, providerID: String?) -> Bool {
        do {
            return try db.updateSessionModel(sessionId: id, modelId: modelID, providerId: providerID) > 0
        } catch {
           AppLog.append("❌ Failed to persist session model: \(error)")
            return false
        }
    }

    /// Persist a chat's working directory and branch (a new tab chat inherits
    /// them from its parent). The owning project is not changed.
    /// Returns true only when a row actually changed.
    /// - Input: id чата, каталог и ветка.
    /// - Output: true, если строка изменилась.
    /// - What: меняет рабочую копию чата, проект не трогает.
    /// - Dependencies: `DatabaseManager.sessions` и его колонки.
    @discardableResult
    package func setSessionWorkingCopy(sessionId id: String, directory: String, branch: String?) -> Bool {
        guard let connection = db.db else { return false }
        do {
            return try connection.run(db.sessions.filter(db.sessionId == id).update(
                db.sessionDirectory <- directory,
                db.sessionBranch <- branch
            )) > 0
        } catch {
           AppLog.append("❌ Failed to persist session directory/branch: \(error)")
            return false
        }
    }

    /// - Input: id чата, путь проекта и рабочий каталог.
    /// - Output: true только после сохранения строки чата и маршрута.
    /// - What: переносит чат в проект без регистрации новых проектов.
    /// - Dependencies: persistProjectBinding.
    @discardableResult
    package func bindSessionToProject(sessionId id: String, projectId: String, directory: String) -> Bool {
        persistProjectBinding(sessionId: id, projectId: projectId, directory: directory, name: nil) != nil
    }

    /// - Input: id чата, путь и название проекта, при необходимости — ожидаемый владелец из базы.
    /// - Output: результат общей транзакции, nil если она не сохранилась.
    /// - What: проверяет заданного владельца и регистрирует отсутствующий проект вместе с привязкой чата.
    /// - Dependencies: persistProjectBinding.
    package func bindSessionToRegisteredProject(sessionId id: String, projectPath: String,
                                                projectName: String,
                                                expectedStoredProjectID: String? = nil) -> DatabaseManager.SessionProjectBinding? {
        persistProjectBinding(sessionId: id, projectId: projectPath, directory: projectPath,
                              name: projectName, expectedStoredProjectID: expectedStoredProjectID)
    }

    /// - Input: id чата, проект, рабочий каталог, необязательные имя и сохранённый владелец.
    /// - Output: результат привязки или nil при отказе.
    /// - What: нормализует пути и логирует ошибки базы, не объявляя успех.
    /// - Dependencies: DatabaseManager.registeredChatRoot, DatabaseManager.bindSessionToProject, AppLog.
    private func persistProjectBinding(sessionId id: String, projectId: String, directory: String,
                                       name: String?, expectedStoredProjectID: String? = nil) -> DatabaseManager.SessionProjectBinding? {
        do {
            return try db.bindSessionToProject(
                sessionId: id,
                projectId: db.registeredChatRoot(projectId),
                directory: db.registeredChatRoot(directory),
                projectNameIfMissing: name,
                expectedStoredProjectID: expectedStoredProjectID
            )
        } catch {
            AppLog.reportFailure("Bind chat to project", error: error)
            return nil
        }
    }

    /// Rename a session in the program database.
    /// Returns true only when a row actually changed.
    /// - Input: id чата и новый заголовок.
    /// - Output: true, если строка изменилась.
    /// - What: переименование в базе программы.
    /// - Dependencies: `DatabaseManager.updateSessionTitle`.
    @discardableResult
    package func renameSession(id: String, title: String) -> Bool {
        do {
            return try db.updateSessionTitle(sessionId: id, title: title) > 0
        } catch {
           AppLog.append("❌ Failed to rename session: \(error)")
            return false
        }
    }

    /// True when the program database still holds this session. Sidebar rows
    /// use it to detect a chat that was deleted outside the UI instead of
    /// opening a permanently empty chat.
    /// - Input: id чата.
    /// - Output: true, если чат есть; ошибка базы читается как «нет».
    /// - What: проверка для строк сайдбара.
    /// - Dependencies: `DatabaseManager.hasSession`.
    package func sessionExists(id: String) -> Bool {
        AppLog.attempt("Check chat \(id) exists") { try db.hasSession(id: id) } ?? false
    }

    /// Есть ли чат в базе, с различием «нет» и «не удалось проверить».
    ///
    /// - Input: `id` — номер чата.
    /// - Output: true/false — ответ БД; nil — БД не готова или ошибка запроса.
    /// - What: в отличие от `sessionExists` не превращает ошибку в «нет»,
    ///   чтобы сбой БД не закрывал вкладки живых чатов.
    /// - Dependencies: `DatabaseManager.hasSession`.
    package func sessionExistence(id: String) -> Bool? {
        AppLog.attempt("Check chat \(id) existence") { try db.hasSession(id: id) }
    }

    /// Hard-delete a session (messages cascade) from the program database.
    /// - Input: id чата.
    /// - Output: true, если чат удалён.
    /// - What: удаляет чат, сообщения уходят каскадом.
    /// - Dependencies: `DatabaseManager.deleteSession`.
    @discardableResult
    package func deleteSession(id: String) -> Bool {
        do {
            return try db.deleteSession(id: id)
        } catch {
           AppLog.append("❌ Failed to delete session: \(error)")
            return false
        }
    }

    /// Archive a session in the program database.
    /// - Input: id чата.
    /// - Output: true, если чат помечен архивным.
    /// - What: архивирует чат в базе программы.
    /// - Dependencies: `DatabaseManager.archiveSession`.
    @discardableResult
    package func archiveSession(id: String) -> Bool {
        do {
            try db.archiveSession(id: id)
            return true
        } catch {
           AppLog.append("❌ Failed to archive session: \(error)")
            return false
        }
    }
    
    // MARK: - Message Persistence

    /// Both `DatabaseManager` and `ProjectDatabaseManager` expose an
    /// `insertMessagePart` with the same shape; this closure lets
    /// `saveMessagePart` write to whichever one is active without
    /// duplicating the per-part-type switch for each backend.
    package typealias MessagePartInserter = (
        _ id: String,
        _ messageId: String,
        _ type: String,
        _ content: String?,
        _ toolName: String?,
        _ toolArgs: String?,
        _ toolResult: String?,
        _ toolCallId: String?,
        _ sequenceOrder: Int
    ) throws -> Void

    /// Сохранить сообщение в базе данных программы.
    /// - Input: сообщение и id чата.
    /// - Output: нет; ошибка базы идёт в лог.
    /// - What: одной транзакцией обновляет сообщение и заменяет все его части.
    /// - Dependencies: `DatabaseManager.inTransaction`, `insertMessage`, `saveMessagePart`.
    package func saveMessage(_ message: Message, sessionId: String) {
        _ = saveMessageReportingFailure(message, sessionId: sessionId)
    }

    /// - Input: сообщение и id чата.
    /// - Output: true только после завершившейся транзакции; false при отказе.
    /// - What: сохраняет тело и части атомарно; пишет ошибку в AppLog.
    /// - Dependencies: `DatabaseManager.inTransaction`, `AppLog.reportFailure`.
    package func saveMessageReportingFailure(_ message: Message, sessionId: String) -> Bool {
        AppLog.debug("💾 saveMessage: id=\(message.id), session=\(sessionId)")
        do {
            // Обновление сообщения, удаление старых частей и вставка новых —
            // один шаг: сбой посередине больше не оставляет сообщение без
            // частей (аудит 2026-12-11, F18).
            try db.inTransaction {
                try db.insertMessage(
                    id: message.id,
                    sessionId: sessionId,
                    role: roleToString(message.role),
                    content: message.content,
                    reasoning: message.reasoning.isEmpty ? nil : message.reasoning,
                    usage: message.usage,
                    metadata: MessageMetadataCodec.encode(
                        sendInfo: message.sendInfo,
                        contextSummary: message.contextSummary,
                        wasInterrupted: message.wasInterrupted,
                        recordedLocalPreparationAttempts: message.role == .assistant ? message.recordedLocalPreparationAttempts : nil,
                        directWaitingProviderText: message.role == .assistant ? message.directWaitingProviderText : nil
                    ),
                    isFinished: message.isFinished
                )
                // Persist every part (text, reasoning, tool_call, steps, images).
                // Stale rows are cleared first: a message is re-saved on every
                // update and a removed part must not linger next to the fresh set.
                try db.deleteMessageParts(messageId: message.id)
                do {
                    try db.recordPointTaskMessage(message, sessionID: sessionId)
                } catch {
                    // A failed auxiliary receipt must not roll back the user's chat.
                    AppLog.reportFailure("Save point context observation", error: error)
                }
                for (index, part) in message.parts.enumerated() {
                    try saveMessagePart(part, messageId: message.id, sequenceOrder: index, insert: db.insertMessagePart)
                }
            }
            AppLog.debug("💾 saveMessage: insertMessage + \(message.parts.count) parts succeeded")
            return true
        } catch {
            AppLog.reportFailure("Save message to chat history", error: error)
            return false
        }
    }

    package init(db: DatabaseManager = .shared, projectHomeDirectory: URL? = nil,
                 apiKeyStore: ProviderAPIKeyStore = ProviderAPIKeyStore()) {
        self.db = db
        self.apiKeyStore = apiKeyStore
        self.projectHomeDirectory = projectHomeDirectory ?? ProjectDatabaseManager.defaultHomeDirectory
    }

}

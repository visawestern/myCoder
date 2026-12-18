import Foundation
import MyCoderCore
import Combine
import SQLite

/// Bridge-слой для интеграции DatabaseManager с существующим AppState
/// Автоматическая синхронизация между памятью и БД
///
/// Потокобезопасность: мост — тонкая обёртка над менеджером SQLite и уже
/// используется из разных потоков (main actor приложения, фоновые задачи
/// сабагентов, HTTP-хендлеры API-сервера). Конformance помечен `@unchecked`,
/// чтобы мост можно было передавать за пределы главного актора без
/// изменения этого, уже существующего, поведения.
///
/// Книга, п. 4.2 — одно из трёх оставшихся исключений `@unchecked Sendable`.
/// Своего изменяемого состояния у моста нет: все поля `let`. Причина
/// исключения — `DatabaseManager`: его SQLite-связь (`Connection` из
/// SQLite.swift) не `Sendable`, а доступ к ней сериализует собственная
/// очередь менеджера и транзакции. Перевод менеджера на `Sendable` — отдельная
/// работа по хранилищу, не правка моста.
/// Тест: `StorageTests/DatabaseBridgeConcurrencyTests`.
package class DatabaseBridge: ObservableObject, @unchecked Sendable {
    package static let shared = DatabaseBridge()
    
    package let db: DatabaseManager
    private let apiKeyStore = ProviderAPIKeyStore.shared

    /// DI-шов: изолированный home для тестов per-project БД. Дефолт — реальный
    /// home (прод-поведение не меняется). `let`, а не `var`: у общего
    /// синглтона параллельные тесты перезаписывали его без синхронизации
    /// (data race, аудит 2026-12-09) — теперь изоляция задаётся экземпляром.
    package let projectHomeDirectory: URL?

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
        let normalizedProjectPath = ChatSession.normalizedPath(projectId)
        guard !normalizedProjectPath.isEmpty else { return [] }
        do {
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
                projectId: isStandalone ? ChatSession.standaloneProjectKey : ChatSession.normalizedPath(projectKey),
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
            AppLog.append("❌ Failed to persist expected task: \(error)")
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

    package func expectedTasks(sessionId: String) -> [ExpectedTask] {
        AppLog.attempt("Load expected tasks of \(sessionId)") {
            try db.expectedTasks(sessionId: sessionId)
        } ?? []
    }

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
        let owner = isStandalone
            ? ChatSession.standaloneProjectKey
            : ChatSession.normalizedPath(projectId)
        do {
            try db.insertSession(
                id: id,
                projectId: owner,
                title: title,
                directory: directory,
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
    /// Вход: `id` — чат; `steps` — шаги правой панели.
    /// Выход: нет; ошибка базы логируется, чат продолжает работать.
    /// Зависимости: `DatabaseManager.setSessionSteps`,
    /// `SessionStepsPersistenceLogic.encode`.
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
    /// Вход: `sessionID` — чат. Выход: шаги или пустой список.
    /// Зависимости: `DatabaseManager.getSessionSteps`,
    /// `SessionStepsPersistenceLogic.decode`.
    package func sessionSteps(forSessionID sessionID: String) -> [TaskStep] {
        SessionStepsPersistenceLogic.decode(
            AppLog.attempt("Read plan steps of \(sessionID)") {
                try db.getSessionSteps(sessionId: sessionID)
            } ?? nil
        )
    }

    /// Persist a session goal in the program database.
    package func setSessionGoal(sessionId id: String, goal: String?) {
        do {
            try db.setSessionGoal(sessionId: id, goal: goal)
        } catch {
           AppLog.append("❌ Failed to persist session goal: \(error)")
        }
    }

    /// Persist the model and provider a chat uses.
    /// Returns true only when a row actually changed.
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

    /// Rebind a session to a project (standalone → project upgrade): updates
    /// the session row (project_id, directory) and the session route so the
    /// chat keeps its history, model and provider but now belongs to the
    /// project folder. Returns true only when the row changed.
    @discardableResult
    package func bindSessionToProject(sessionId id: String, projectId: String, directory: String) -> Bool {
        let normalized = ChatSession.normalizedPath(projectId)
        do {
            let updated = try db.updateSessionProject(
                sessionId: id,
                projectId: normalized,
                directory: ChatSession.normalizedPath(directory)
            )
            try db.setSessionRoute(sessionId: id, projectPath: normalized)
            return updated > 0
        } catch {
           AppLog.append("❌ Failed to bind session \(id) to project \(normalized): \(error)")
            return false
        }
    }

    /// Rename a session in the program database.
    /// Returns true only when a row actually changed.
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
    package func saveMessage(_ message: Message, sessionId: String) {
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
                        contextSummary: message.contextSummary
                    ),
                    isFinished: message.isFinished
                )
                // Persist every part (text, reasoning, tool_call, steps, images).
                // Stale rows are cleared first: a message is re-saved on every
                // update and a removed part must not linger next to the fresh set.
                try db.deleteMessageParts(messageId: message.id)
                for (index, part) in message.parts.enumerated() {
                    try saveMessagePart(part, messageId: message.id, sequenceOrder: index, insert: db.insertMessagePart)
                }
            }
            AppLog.debug("💾 saveMessage: insertMessage + \(message.parts.count) parts succeeded")
        } catch {
            AppLog.append("❌ Failed to save message: \(error)")
        }
    }

    // MARK: - Provider & API Key Management
    
    /// Миграция провайдеров в БД + API keys в UserDefaults
    package func migrateProvidersToSecureStorage(providers: [CustomProvider]) {
        for provider in providers {
            // Save API key to UserDefaults
            let apiKey = provider.apiKey
            if !apiKey.isEmpty {
                do {
                    try apiKeyStore.saveAPIKey(apiKey, for: provider.id)
                   AppLog.append("✅ Migrated API key for provider: \(provider.id)")
                } catch {
                   AppLog.append("❌ Failed to migrate API key for \(provider.id): \(error)")
                }
            }
            
            // Save provider metadata to DB (future implementation)
            // Provider table insert here
        }
    }
    
    /// Получить API key провайдера из UserDefaults
    package func getProviderAPIKey(providerId: String) -> String? {
        guard apiKeyStore.hasAPIKey(for: providerId) else { return nil }
        do {
            return try apiKeyStore.getAPIKey(for: providerId)
        } catch {
           AppLog.append("⚠️ Failed to read API key for provider \(providerId): \(error)")
            return nil
        }
    }
    
    /// Проверить наличие API key
    package func hasProviderAPIKey(providerId: String) -> Bool {
        apiKeyStore.hasAPIKey(for: providerId)
    }
    
    /// Сохранить новый API key
    package func saveProviderAPIKey(providerId: String, apiKey: String) {
        do {
            try apiKeyStore.saveAPIKey(apiKey, for: providerId)
        } catch {
           AppLog.append("❌ Failed to save API key: \(error)")
        }
    }
    
    /// Удалить API key провайдера
    package func deleteProviderAPIKey(providerId: String) {
        do {
            try apiKeyStore.deleteAPIKey(for: providerId)
        } catch {
           AppLog.append("❌ Failed to delete API key: \(error)")
        }
    }
    
    // MARK: - Full-Text Search
    
    /// Поиск сообщений через FTS5
    package func searchMessages(query: String) -> [String] {
        do {
            return try db.searchMessages(query: query, limit: 50)
        } catch {
           AppLog.append("❌ Search failed: \(error)")
            return []
        }
    }
    
    // MARK: - Maintenance
    
    /// Выполнить maintenance если нужно (vacuum раз в неделю)
    package func performMaintenanceIfNeeded() {
        db.performMaintenanceIfNeeded()
    }
    
    // MARK: - Helper Methods
    
    /// Преобразует роль сообщения в строку для БД.
    ///
    /// - Input: role — MessageRole.
    /// - Output: String — user, assistant или system.
    /// - What: Прямое сопоставление case → строка.
    /// - Dependencies: MessageRole
    package func roleToString(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }
    
    /// Преобразует строку из БД в роль сообщения.
    ///
    /// - Input: string — сохранённое значение роли.
    /// - Output: MessageRole — соответствующая роль; неизвестная строка трактуется как .user.
    /// - What: switch по строкам user/assistant/system с запасным вариантом .user.
    /// - Dependencies: MessageRole
    package func stringToRole(_ string: String) -> MessageRole {
        switch string {
        case "user": return .user
        case "assistant": return .assistant
        case "system": return .system
        default: return .user
        }
    }

    /// Декодирует JSON с параметрами отправки сообщения.
    ///
    /// - Input: json — JSON-строка или nil.
    /// - Output: MessageSendInfo? — nil при nil, неверной кодировке или ошибке декодирования.
    /// - What: Переводит строку в UTF-8 Data и декодирует через JSONDecoder.
    /// - Dependencies: MessageSendInfo, JSONDecoder
    package static func decodeSendInfo(_ json: String?) -> MessageSendInfo? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return AppLog.attempt("Decode message send info") {
            try JSONDecoder().decode(MessageSendInfo.self, from: data)
        }
    }

    /// Кодирует параметры отправки сообщения в JSON-строку.
    ///
    /// - Input: info — MessageSendInfo или nil.
    /// - Output: String? — JSON или nil при nil/ошибке кодирования.
    /// - What: Кодирует через JSONEncoder и превращает Data в UTF-8 строку.
    /// - Dependencies: MessageSendInfo, JSONEncoder
    package static func encodeSendInfo(_ info: MessageSendInfo?) -> String? {
        guard let info,
              let data = AppLog.attempt("Encode message send info", { try JSONEncoder().encode(info) })
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
    package init(db: DatabaseManager = .shared, projectHomeDirectory: URL? = nil) {
        self.db = db
        self.projectHomeDirectory = projectHomeDirectory
    }

}

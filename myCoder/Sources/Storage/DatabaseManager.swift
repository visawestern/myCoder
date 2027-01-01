import Foundation
import SQLite
import MyCoderCore

/// Evidence for one connection's schema preparation and bounded startup reads.
/// This is not evidence of UI readiness, migration recovery or backup expiry.
package struct DatabaseStartupReadReceipt: Equatable, Sendable {
    private let generation: UUID

    fileprivate init() { generation = UUID() }

    var ordinaryWriterEpoch: String { generation.uuidString }

    /// Opaque exact prepared-connection visit for guidance ownership comparisons.
    /// It neither creates a new generation nor authorizes any database operation.
    package var guidanceVisitIdentity: UUID { generation }
}

/// Централизованный менеджер SQLite базы данных для MiMo
/// Использует SQLite.swift для type-safe queries
///
/// Книга, п. 4.2 — одно из трёх оставшихся исключений `@unchecked Sendable`.
/// Менеджер работает из разных потоков (главный актор, фоновые задачи
/// сабагентов, HTTP-хендлеры API-сервера). Типы SQLite.swift (`Connection`,
/// `Table`, `Expression`) не помечены `Sendable`, поэтому проверку компилятора
/// получить нельзя. Безопасность держится на двух вещах:
/// - ссылку на связь (`db`) читают и меняют только под `connectionLock`:
///   сброс и повторное открытие сериализованы отдельно; связь публикуется
///   только после подготовки схемы, а запросы могут дочитать старый снимок;
/// - сами запросы сериализует `Connection`: у SQLite.swift своя
///   последовательная очередь на каждую связь.
/// Колонки (`Table`, `Expression`) — неизменяемые `let`.
/// Тест: `StorageTests/DatabaseManagerConcurrencyTests`.
package final class DatabaseManager: @unchecked Sendable {
    /// Общий экземпляр процесса (книга, п. 3.4): одно подключение и одна
    /// подготовка схемы на файл `mycoder.db`; два менеджера одного файла гоняли бы
    /// миграции и запись друг против друга.
    package static let shared = DatabaseManager()
    
    /// Current schema version — increment when tables change
    package static let schemaVersion: Int = 18

    /// Охраняет `connectionStorage` и подтверждение именно этой связи.
    /// Без замка чтение `db` в одном потоке и
    /// `db = nil` при сбросе кэша в другом — гонка данных за ссылку.
    private let connectionLock = NSLock()
    private var connectionStorage: Connection?
    private var startupReadReceiptStorage: DatabaseStartupReadReceipt?
    /// Сериализует операции открытия, отсоединения и очистки. Не блокирует
    /// обычные запросы: они читают снимок под коротким `connectionLock`.
    let lifecycleLock = NSLock()
    /// In-memory denial epoch for an observed session mode owner; under lifecycleLock.
    var contextModeAuthorityEpochs: [Data: UUID] = [:]

    /// Текущая связь с базой; `nil` до открытия и после `disconnectForReset`.
    /// Чтение и запись атомарны (`connectionLock`), каждый вызов берёт
    /// снимок ссылки и дальше работает с ним.
    package var db: Connection? {
        get { connectionLock.withLock { connectionStorage } }
        set {
            connectionLock.withLock {
                connectionStorage = newValue
                startupReadReceiptStorage = nil
            }
        }
    }

    /// Nil for an unavailable, manually supplied, or partially prepared connection.
    package var startupReadReceipt: DatabaseStartupReadReceipt? {
        connectionLock.withLock { startupReadReceiptStorage }
    }

    /// - Input: exact connection captured by the caller.
    /// - Output: its prepared generation or nil on substitution/unprepared identity.
    /// - What: read identity and receipt atomically, without SQL or connection mutation.
    /// - Dependencies: existing connectionLock and startupReadReceiptStorage.
    func preparedReceipt(for connection: Connection) -> DatabaseStartupReadReceipt? {
        connectionLock.withLock {
            guard connectionStorage === connection else { return nil }
            return startupReadReceiptStorage
        }
    }
    /// - Input: exact connection retained under the lifecycle lock before full reset.
    /// - Output: no prepared generation remains for that connection, or throws on substitution.
    /// - What: prevent old reads/admission receipts from crossing schema teardown.
    /// - Dependencies: connectionLock and exact connection identity.
    func invalidatePreparedReceiptForReset(on connection: Connection) throws {
        try connectionLock.withLock {
            guard connectionStorage === connection else { throw DatabaseError.notInitialized }
            startupReadReceiptStorage = nil
        }
    }

    /// - Input: exact same connection after successful full schema recreation.
    /// - Output: a fresh verified prepared generation, or throws without publishing authority.
    /// - What: never reissue the old generation; verify schema and reads before publication.
    /// - Dependencies: DatabaseStartupReadVerification and connectionLock.
    func publishPreparedReceiptAfterReset(on connection: Connection) throws {
        try DatabaseStartupReadVerification.verify(connection, schemaVersion: Self.schemaVersion)
        let receipt = DatabaseStartupReadReceipt()
        try connectionLock.withLock {
            guard connectionStorage === connection, startupReadReceiptStorage == nil
            else { throw DatabaseError.notInitialized }
            startupReadReceiptStorage = receipt
        }
    }

    package let dbPath: String
    package let isInMemory: Bool
    package let queue = DispatchQueue(label: "com.mimo.database", qos: .userInitiated)
    
    // MARK: - Table Definitions
    
    // Projects table
    package let projects = Table("projects")
    package let projectId = Expression<String>("id")
    package let projectName = Expression<String>("name")
    package let projectPath = Expression<String>("path")
    package let projectCreatedAt = Expression<Int64>("created_at")
    package let projectLastOpenedAt = Expression<Int64>("last_opened_at")
    package let projectGitRemote = Expression<String?>("git_remote")
    package let projectGitBranch = Expression<String?>("git_branch")
    package let projectIsPinned = Expression<Bool>("is_pinned")
    package let projectColor = Expression<String?>("color")
    package let projectIcon = Expression<String?>("icon")
    package let projectMetadata = Expression<String?>("metadata")
    package let projectDefaultAccessLevel = Expression<String?>("default_access_level")
    package let projectCustomInstructions = Expression<String?>("custom_instructions")
    package let projectEnvVars = Expression<Data?>("env_vars_encrypted")
    /// Minted once when a project is first registered and never changed
    /// afterwards, independent of `id` (which, per the storage-reset fix,
    /// equals the project's normalized path and therefore changes if the
    /// project is ever re-linked at a new path after being moved/renamed).
    package let projectStableId = Expression<String?>("stable_id")
    /// Project administration state. It used to live in a side file
    /// (`~/.mycoder/projects.json`); the global database is now the single
    /// source of truth for projects (user directive 2026-10-28).
    package let projectArchivedAt = Expression<Int64?>("archived_at")
    package let projectDefaultProviderId = Expression<String?>("default_provider_id")
    package let projectDefaultModelId = Expression<String?>("default_model_id")

    // Sessions table
    package let sessions = Table("sessions")
    package let sessionId = Expression<String>("id")
    package let sessionProjectId = Expression<String>("project_id")
    package let sessionTitle = Expression<String>("title")
    package let sessionCreatedAt = Expression<Int64>("created_at")
    package let sessionUpdatedAt = Expression<Int64>("updated_at")
    package let sessionDirectory = Expression<String>("directory")
    package let sessionBranch = Expression<String?>("branch")
    package let sessionAgentMode = Expression<String>("agent_mode")
    package let sessionModelId = Expression<String?>("model_id")
    package let sessionProviderId = Expression<String?>("provider_id")
    package let sessionParentId = Expression<String?>("parent_session_id")
    package let sessionIsArchived = Expression<Bool>("is_archived")
    package let sessionTokensUsed = Expression<Int64>("tokens_used")
    package let sessionCostUsd = Expression<Double>("cost_usd")
    package let sessionActiveTimeSeconds = Expression<Int64>("active_time_seconds")
    package let sessionMetadata = Expression<String?>("metadata")
    package let sessionGoal = Expression<String?>("session_goal")
    package let sessionDraftText = Expression<String?>("draft_text")
    package let sessionDraftAttachments = Expression<String?>("draft_attachments")
    package let sessionContextMode = Expression<String?>("context_mode")
    package let sessionSubagentStatus = Expression<String?>("subagent_status")

    // Session routes table — durable mapping "session id -> owning project
    // path". Session/message storage lives in the per-project database, but
    // the in-memory routing map is rebuilt on every launch, so without this
    // table a session opened outside the project's own sidebar (recent chats,
    // grid view, deep link) resolves to no project at all and its history
    // lands in the global database instead of the project one.
    package let sessionRoutes = Table("session_routes")
    package let sessionRouteSessionId = Expression<String>("session_id")
    package let sessionRouteProjectPath = Expression<String>("project_path")
    package let sessionRouteUpdatedAt = Expression<Int64>("updated_at")

    // Expected tasks table — directives sent while a turn was running, in
    // orchestrator mode. They are children of a chat: deleting the chat
    // cascades. Payloads (files/images/paths) are JSON text.
    package let expectedTasks = Table("expected_tasks")
    package let expectedTaskId = Expression<String>("id")
    package let expectedTaskSessionId = Expression<String>("session_id")
    package let expectedTaskText = Expression<String>("text")
    package let expectedTaskFiles = Expression<String>("files")
    package let expectedTaskImages = Expression<String>("images")
    package let expectedTaskCreatedAt = Expression<Int64>("created_at")
    package let expectedTaskStatus = Expression<String>("status")
    package let expectedTaskDisposition = Expression<String>("disposition")
    package let expectedTaskReason = Expression<String?>("reason")
    package let expectedTaskTargetFiles = Expression<String>("target_files")
    package let expectedTaskConflictFiles = Expression<String>("conflict_files")
    package let expectedTaskChildSessionId = Expression<String?>("child_session_id")
    package let expectedTaskVerifySessionId = Expression<String?>("verify_session_id")
    package let expectedTaskVerifyRequired = Expression<Bool>("verify_required")
    package let expectedTaskFinishedAt = Expression<Int64?>("finished_at")
    package let expectedTaskDeferTrigger = Expression<String?>("defer_trigger")
    
    // Messages table
    package let messages = Table("messages")
    package let messageId = Expression<String>("id")
    package let messageSessionId = Expression<String>("session_id")
    package let messageRole = Expression<String>("role")
    package let messageContent = Expression<String>("content")
    package let messageCreatedAt = Expression<Int64>("created_at")
    package let messageModelId = Expression<String?>("model_id")
    package let messageProviderId = Expression<String?>("provider_id")
    package let messagePromptTokens = Expression<Int64?>("prompt_tokens")
    package let messageCompletionTokens = Expression<Int64?>("completion_tokens")
    package let messageCostUsd = Expression<Double?>("cost_usd")
    package let messageReasoning = Expression<String?>("reasoning")
    package let messageIsStreaming = Expression<Bool>("is_streaming")
    package let messageIsFinished = Expression<Bool>("is_finished")
    package let messageParentMessageId = Expression<String?>("parent_message_id")
    package let messageEditOfMessageId = Expression<String?>("edit_of_message_id")
    package let messageMetadata = Expression<String?>("metadata")
    /// Stable tie-breaker for messages saved within the same second. History
    /// paging and the navigator index must use the SAME total order, otherwise
    /// a window can skip or duplicate a row at a page boundary.
    package let messageRowID = Expression<Int64>("rowid")
    
    // Message Parts table
    package let messageParts = Table("message_parts")
    package let partId = Expression<String>("id")
    package let partMessageId = Expression<String>("message_id")
    package let partType = Expression<String>("type")
    package let partContent = Expression<String?>("content")
    package let partToolName = Expression<String?>("tool_name")
    package let partToolArgs = Expression<String?>("tool_args")
    package let partToolResult = Expression<String?>("tool_result")
    package let partToolCallId = Expression<String?>("tool_call_id")
    package let partSequenceOrder = Expression<Int64>("sequence_order")
    
    // Tool Calls table
    package let toolCalls = Table("tool_calls")
    package let toolCallId = Expression<String>("id")
    package let toolCallMessageId = Expression<String>("message_id")
    package let toolCallName = Expression<String>("tool_name")
    package let toolCallArguments = Expression<String>("arguments")
    package let toolCallResult = Expression<String?>("result")
    package let toolCallStatus = Expression<String>("status")
    package let toolCallStartedAt = Expression<Int64>("started_at")
    package let toolCallCompletedAt = Expression<Int64?>("completed_at")
    package let toolCallErrorMessage = Expression<String?>("error_message")
    package let toolCallExecutionTimeMs = Expression<Int64?>("execution_time_ms")
    
    // File Changes table
    package let fileChanges = Table("file_changes")
    package let fileChangeId = Expression<String>("id")
    package let fileChangeToolCallId = Expression<String>("tool_call_id")
    package let fileChangePath = Expression<String>("file_path")
    package let fileChangeOperation = Expression<String>("operation")
    package let fileChangeContentBefore = Expression<Data?>("content_before_compressed")
    package let fileChangeContentAfter = Expression<Data?>("content_after_compressed")
    package let fileChangeDiff = Expression<String?>("diff")
    package let fileChangeTimestamp = Expression<Int64>("timestamp")
    
    // Undo Stack table
    package let undoStack = Table("undo_stack")
    package let undoId = Expression<String>("id")
    package let undoSessionId = Expression<String>("session_id")
    package let undoActionType = Expression<String>("action_type")
    package let undoTargetPath = Expression<String?>("target_path")
    package let undoSnapshotId = Expression<String?>("snapshot_id")
    package let undoMetadata = Expression<String?>("metadata")
    package let undoCreatedAt = Expression<Int64>("created_at")
    package let undoCanUndo = Expression<Bool>("can_undo")
    
    // Providers table
    package let providers = Table("providers")
    package let providerId = Expression<String>("id")
    package let providerName = Expression<String>("name")
    package let providerType = Expression<String>("type")
    package let providerApiKeyStoreId = Expression<String?>("api_key_apiKeyStore_id")
    package let providerBaseUrl = Expression<String?>("base_url")
    package let providerIsEnabled = Expression<Bool>("is_enabled")
    package let providerSupportsToolcall = Expression<Bool>("supports_toolcall")
    package let providerSupportsAcp = Expression<Bool>("supports_acp")
    package let providerIsOnline = Expression<Bool>("is_online")
    package let providerLastHealthCheck = Expression<Int64?>("last_health_check")
    package let providerCreatedAt = Expression<Int64>("created_at")
    package let providerMetadata = Expression<String?>("metadata")
    
    // MARK: - Initialization
    
    private init() {
        // Audit 2026-09-13 (user DB pollution): `swift test` runs via
        // swift-testing, which does NOT load XCTest — the old "test" path
        // never fired and every DatabaseBridge.shared call in tests wrote
        // into the REAL ~/.mycoder/mycoder.db (245 junk sessions accumulated
        // across 106 runs, verified live). Under any test runner the
        // singleton becomes an in-memory database: tests that assert on it
        // still work, production data is never touched.
        if TestRunDetector.isRunningTests {
            self.isInMemory = true
            self.dbPath = ":memory:"
        } else {
            self.isInMemory = false
            let homeDir = FileManager.default.homeDirectoryForCurrentUser
            let appDir = MyCoderPaths.appDir(homeDirectory: homeDir)
            AppLog.attempt("Create app directory \(appDir.path)") {
                try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
            }
            self.dbPath = appDir.appendingPathComponent(MyCoderPaths.globalDatabaseFilename).path
        }
        openPreparedConnection()
    }
    
    /// Create in-memory database for testing purposes
    /// - Input: нет
    /// - Output: DatabaseManager
    /// - What: Create in-memory database for testing purposes
    /// - Dependencies: `DatabaseManager`
    package static func createInMemory() -> DatabaseManager {
        let manager = DatabaseManager(inMemory: true)
        return manager
    }
    
    /// In-memory instance for tests (E30: a real DB with >100 projects must
    /// prove the sidebar list is not silently capped).
    package init(inMemory: Bool) {
        self.isInMemory = true
        self.dbPath = ":memory:"
        openPreparedConnection()
    }

    /// - Input: a database URL in an isolated caller-owned directory.
    /// - Output: a manager that prepares this file instead of the global database.
    /// - What: applies the ordinary open path to an explicit database fixture.
    /// - Dependencies: openPreparedConnection.
    init(preparingAt url: URL) {
        self.isInMemory = false
        self.dbPath = url.path
        openPreparedConnection()
    }
    
    /// - Input: none (uses `dbPath`).
    /// - Output: none; `db` is open when the file could be opened.
    /// - What: opens the database, creates missing tables, brings the schema
    ///   up to date, then builds indexes and the search index. Constructors
    ///   call before publishing self; reopens hold the lifecycle lock. Migrations run
    ///   BEFORE the indexes: an index over a new column used to fail on an old
    ///   file, which aborted start-up before the migration that adds the
    ///   column, every launch (audit 2026-12-11, F28). Each later step runs
    ///   even if an earlier one failed, and missing columns are re-added on
    ///   every start, so a half-migrated file heals itself.
    /// - Dependencies: SQLite.swift, `createTables`, `runMigrationsIfNeeded`,
    ///   `ensureLatestSchemaColumns`, `createIndexes`, `createFTS5Index`.
    func openPreparedConnection() {
        let connection: Connection
        do {
            connection = try Connection(dbPath)
            connection.busyTimeout = 30.0
        } catch {
           AppLog.append("❌ DatabaseManager open error: \(error)")
            return
        }
        let steps: [(String, (Connection) throws -> Void)] = [
            ("tables", createTables(on:)),
            ("migrations", runMigrationsIfNeeded(on:)),
            ("schema columns", ensureLatestSchemaColumns(on:)),
            ("indexes", createIndexes(on:)),
            ("session root aliases", repairSystemChatRoots(on:)),
            ("search index", createFTS5Index(on:)),
        ]
        var allStepsSucceeded = true
        for (name, step) in steps {
            do {
                try step(connection)
            } catch {
                allStepsSucceeded = false
                AppLog.append("❌ DatabaseManager init error (\(name)): \(error)")
            }
        }
        if allStepsSucceeded {
            createOptionalPassiveUserAnchorIndex(on: connection)
        }
        let receipt = allStepsSucceeded ? verifyStartupReads(on: connection) : nil
        if receipt != nil {
            do { try CommandDisabledSQLiteStore.prepare(on: connection) }
            catch { AppLog.reportFailure("Prepare disabled command settings", error: error) }
        }
        // Keep degraded reads possible as before, but never treat a non-nil
        // handle alone as evidence. Publish both under the same lock.
        connectionLock.withLock {
            connectionStorage = connection
            startupReadReceiptStorage = receipt
        }
    }

    /// - Input: the exact candidate connection, after schema setup.
    /// - Output: a new receipt only when the bounded SQLite checks succeed.
    /// - What: reports a failed verification without changing availability.
    /// - Dependencies: DatabaseStartupReadVerification, AppLog.
    private func verifyStartupReads(on connection: Connection) -> DatabaseStartupReadReceipt? {
        do {
            try DatabaseStartupReadVerification.verify(connection, schemaVersion: Self.schemaVersion)
            return DatabaseStartupReadReceipt()
        } catch {
            AppLog.reportFailure("Verify prepared database reads", error: error)
            return nil
        }
    }
    
}


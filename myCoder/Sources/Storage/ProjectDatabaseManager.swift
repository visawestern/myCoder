import Foundation
import Synchronization
import SQLite
#if canImport(SQLite3)
import SQLite3
import MyCoderCore
#endif


/// Manages one project's tables inside the SINGLE global SQLite database
/// (`~/.mycoder/mycoder.db`). User directive 2026-11-14: «БАЗА ОДНА» —
/// there is no per-project `<project>/.mycoder/project.db` file anymore; every
/// project's tables live in the one shared file under a namespace prefix
/// (`ProjectTableNamespace`), keeping the history, request history, undo
/// stack, spec wizard and memory of all projects in one database.
///
/// Instances are only ever created through the `manager(forProjectPath:)`
/// pool so that concurrent callers reuse the same open SQLite connection
/// per project instead of racing to open the file multiple times.
package final class ProjectDatabaseManager {
    package static let schemaVersion = 1

    /// Normalized absolute path to the project root this database belongs to.
    package let projectPath: String
    /// The single global database file (the same for every project).
    package let databaseFileURL: URL
    /// Table-name prefix for this project inside the global database.
    package let tablePrefix: String

    package let db: Connection
    /// Serializes `lastAccessedAt` mutation/reads: `touch()` runs on the
    /// static pool queue while other threads read the property directly;
    /// an unsynchronized Date write is a data race (audit ARCH-03).
    package let accessLock = NSLock()
    package var lastAccessedAt: Date {
        accessLock.lock()
        defer { accessLock.unlock() }
        return _lastAccessedAt
    }
    package var _lastAccessedAt: Date

    /// Current SQLite journal mode of the connection — "wal" after the E21
    /// setup in `openConnection`. Exposed for diagnostics and the E21 test.
    /// (Stepped via `failableNext` — `.next()` force-unwraps the step error.)
    package var journalMode: String? {
        guard let row = AppLog.attempt("Read journal mode", {
            try db.prepare("PRAGMA journal_mode").failableNext()
        }) ?? nil,
              let mode = row[0] as? String else { return nil }
        return mode
    }

    // MARK: - Table Definitions (all names are prefixed with the project's
    // namespace so one global file can host many projects side by side).

    package let sessions: Table
    package let sessionId = Expression<String>("id")
    package let sessionTitle = Expression<String>("title")
    package let sessionCreatedAt = Expression<Int64>("created_at")
    package let sessionUpdatedAt = Expression<Int64>("updated_at")
    package let sessionDirectory = Expression<String>("directory")
    package let sessionBranch = Expression<String?>("branch")
    package let sessionAgentMode = Expression<String>("agent_mode")
    package let sessionModelId = Expression<String?>("model_id")
    package let sessionProviderId = Expression<String?>("provider_id")
    package let sessionParentId = Expression<String?>("parent_session_id")
    package let sessionSubagentStatus = Expression<String?>("subagent_status")
    package let sessionIsArchived = Expression<Bool>("is_archived")
    package let sessionTokensUsed = Expression<Int64>("tokens_used")
    package let sessionCostUsd = Expression<Double>("cost_usd")
    package let sessionActiveTimeSeconds = Expression<Int64>("active_time_seconds")
    package let sessionMetadata = Expression<String?>("metadata")
    package let sessionGoal = Expression<String?>("session_goal")

    package let messages: Table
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

    package let messageParts: Table
    package let partId = Expression<String>("id")
    package let partMessageId = Expression<String>("message_id")
    package let partType = Expression<String>("type")
    package let partContent = Expression<String?>("content")
    package let partToolName = Expression<String?>("tool_name")
    package let partToolArgs = Expression<String?>("tool_args")
    package let partToolResult = Expression<String?>("tool_result")
    package let partToolCallId = Expression<String?>("tool_call_id")
    package let partSequenceOrder = Expression<Int64>("sequence_order")

    package let toolCalls: Table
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

    package let fileChanges: Table
    package let fileChangeId = Expression<String>("id")
    package let fileChangeToolCallId = Expression<String>("tool_call_id")
    package let fileChangePath = Expression<String>("file_path")
    package let fileChangeOperation = Expression<String>("operation")
    package let fileChangeContentBefore = Expression<Data?>("content_before_compressed")
    package let fileChangeContentAfter = Expression<Data?>("content_after_compressed")
    package let fileChangeDiff = Expression<String?>("diff")
    package let fileChangeTimestamp = Expression<Int64>("timestamp")

    package let undoStack: Table
    package let undoId = Expression<String>("id")
    package let undoSessionId = Expression<String>("session_id")
    package let undoActionType = Expression<String>("action_type")
    package let undoTargetPath = Expression<String?>("target_path")
    package let undoSnapshotId = Expression<String?>("snapshot_id")
    package let undoMetadata = Expression<String?>("metadata")
    package let undoCreatedAt = Expression<Int64>("created_at")
    package let undoCanUndo = Expression<Bool>("can_undo")

    package let requestHistory: Table
    package let requestHistoryId = Expression<String>("id")
    package let requestHistorySessionId = Expression<String?>("session_id")
    package let requestHistoryType = Expression<String>("type")
    package let requestHistoryPayload = Expression<String>("payload")
    package let requestHistoryCreatedAt = Expression<Int64>("created_at")

    package let projectMetadata: Table
    package let projectMetadataKey = Expression<String>("key")
    package let projectMetadataValue = Expression<String>("value")

    // MARK: - Initialization

    private init(projectPath: String, databaseFileURL: URL, db: Connection, tablePrefix: String) {
        self.projectPath = projectPath
        self.databaseFileURL = databaseFileURL
        self.db = db
        self.tablePrefix = tablePrefix
        self.sessions = Table("\(tablePrefix)_sessions")
        self.messages = Table("\(tablePrefix)_messages")
        self.messageParts = Table("\(tablePrefix)_message_parts")
        self.toolCalls = Table("\(tablePrefix)_tool_calls")
        self.fileChanges = Table("\(tablePrefix)_file_changes")
        self.undoStack = Table("\(tablePrefix)_undo_stack")
        self.requestHistory = Table("\(tablePrefix)_request_history")
        self.projectMetadata = Table("\(tablePrefix)_project_metadata")
        self._lastAccessedAt = Date()
    }

    /// Borrowed name of a table for this project inside the global database.
    ///
    /// Вход: базовое имя таблицы (например "sessions").
    /// Выход: полное имя таблицы в единой БД.
    /// Зависимости: нет (использует `tablePrefix`).
    /// - Input: `base` — String
    /// - Output: String
    /// - What: Borrowed name of a table for this project inside the global database.
    /// - Dependencies: нет
    package func tableName(base: String) -> String {
        "\(tablePrefix)_\(base)"
    }

    /// Opens (creating if needed) the database for the given project path.
    /// The project directory must already exist on disk — this deliberately
    /// refuses to create directories for arbitrary strings so callers can't
    /// litter the filesystem by passing a non-project identifier by mistake.
    /// - Input: `projectPath` — String
    /// - Output: ProjectDatabaseManager
    /// - What: Opens (creating if needed) the database for the given project path. The project directory must already exist on disk — this deliberately refuses to create directories for arbitrary strings so callers can't litter the filesystem by passing a non-project identifier by mistake.
    /// - Dependencies: `ProjectDatabaseManager`, `FileManager.default`
    package static func open(projectPath: String) throws -> ProjectDatabaseManager {
        try open(projectPath: projectPath,
                 homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Path of the SINGLE global database file. Under a test runner with the
    /// real user home, the path points to an isolated temporary file so unit
    /// tests never pollute the real `~/.mycoder/mycoder.db` (same audit
    /// pattern as `DatabaseManager`, audit 2026-09-13). When a caller passes
    /// a custom home (tests, previews), that home is honoured — destructive
    /// integrity tests can then point at their own scratch database.
    /// - Input: `homeDirectory` — URL
    /// - Output: URL
    /// - What: Path of the SINGLE global database file. Under a test runner with the real user home, the path points to an isolated temporary file so unit tests never pollute the real `~/.mycoder/mycoder.db` (same audit pattern as `DatabaseManager`, audit 2026-09-13). When a caller passes a custom home (tests, previews), that home is honoured — destructive integrity tests can then point at their own scratch database.
    /// - Dependencies: `FileManager.default`, `TestRunDetector.isRunningTests`, `MyCoderPaths.globalDatabaseURL`
    package static func currentDatabaseURL(homeDirectory: URL) -> URL {
        let realHome = FileManager.default.homeDirectoryForCurrentUser
        if TestRunDetector.isRunningTests, homeDirectory == realHome {
            return testTemporaryDirectory
                .appendingPathComponent("mycoder-test-global.db")
        }
        return MyCoderPaths.globalDatabaseURL(homeDirectory: homeDirectory)
    }

    /// Where the project's data lives. Директива 2026-11-14: БАЗА ОДНА —
    /// every project shares `~/.mycoder/mycoder.db`; the per-project
    /// `<project>/.mycoder/project.db` file is gone. `attemptCreate` is
    /// kept for signature compatibility (legacy callers/tests).
    /// - Input: `projectPath` — String, `homeDirectory` — URL, `attemptCreate` — (URL) -> Bool
    /// - Output: URL
    /// - What: Where the project's data lives. Директива 2026-11-14: БАЗА ОДНА — every project shares `~/.mycoder/mycoder.db`; the per-project `<project>/.mycoder/project.db` file is gone. `attemptCreate` is kept for signature compatibility (legacy callers/tests).
    /// - Dependencies: нет
    package static func resolveDatabaseURL(
        projectPath: String,
        homeDirectory: URL,
        attemptCreate: (URL) -> Bool = { _ in true }
    ) -> URL {
        MyCoderPaths.globalDatabaseURL(homeDirectory: homeDirectory)
    }

    /// True when the project already has data in the single global database
    /// (its namespace tables exist). Discovery uses it to avoid opening (and
    /// thereby creating) namespaces for registered projects the user never
    /// actually used. The legacy per-project `project.db` file is no longer
    /// a storage location (директива 2026-11-14).
    /// - Input: `projectPath` — String, `homeDirectory` — URL
    /// - Output: Bool
    /// - What: True when the project already has data in the single global database (its namespace tables exist). Discovery uses it to avoid opening (and thereby creating) namespaces for registered projects the user never actually used. The legacy per-project `project.db` file is no longer a storage location (директива 2026-11-14).
    /// - Dependencies: `FileManager.default`, `ChatSession.normalizedPath`, `Connection`, `SELECT`, `FROM`, `WHERE`
    package static func hasExistingDatabase(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let normalized = ChatSession.normalizedPath(projectPath)
        let globalURL = currentDatabaseURL(homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: globalURL.path),
              let connection = AppLog.attempt("Open program database read-only", {
                  try Connection(globalURL.path, readonly: true)
              }) else {
            return false
        }
        let prefix = resolveNamespacePrefix(projectPath: normalized)
        let probe = "\(prefix)_project_metadata"
        guard let rows = AppLog.attempt("Probe project namespace \(prefix)", {
            try connection.prepare(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
                probe
            )
        }) else { return false }
        return rows.makeIterator().next() != nil
    }

    /// Checks that a prefix is safe to interpolate into table names.
    ///
    /// - Input: raw prefix text.
    /// - Output: true only for `p_` followed by 16 lowercase hex digits.
    /// - What: rejects SQL metacharacters, uppercase and wrong-length values
    ///   before the string becomes an SQL identifier.
    /// - Dependencies: none (pure character inspection).
    package static func isValidNamespacePrefix(_ value: String) -> Bool {
        guard value.count == 18, value.hasPrefix("p_") else { return false }
        return value.dropFirst(2).utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
    }

    /// Префикс namespace проекта — детерминированный хэш канонического пути.
    ///
    /// Директива владельца 2026-12-13: никакого `<project>/.mycoder`, включая
    /// `namespace.txt`. Identity проекта больше не переносится вместе с
    /// папкой: переименованный проект получает новый namespace (старый не
    /// мигрируется — владелец предпочёл чистые чаты переносу).
    ///
    /// Вход: путь проекта.
    /// Выход: префикс таблиц (`p_<hex>`).
    /// Зависимости: `ProjectTableNamespace`, `IdentifierNormalization`.
    /// - Input: `projectPath` — String
    /// - Output: String
    /// - What: Префикс namespace проекта — детерминированный хэш канонического пути.
    /// - Dependencies: `ProjectTableNamespace.tablePrefix`, `IdentifierNormalization.projectID`
    package static func resolveNamespacePrefix(projectPath: String) -> String {
        ProjectTableNamespace.tablePrefix(
            projectID: IdentifierNormalization.projectID(for: projectPath)
        )
    }

    /// `open(projectPath:)` with an injectable home directory. The home
    /// parameter keeps E13's testable home: the single global database lives
    /// at `<home>/.mycoder/mycoder.db` for every project.
    /// - Input: `projectPath` — String, `homeDirectory` — URL
    /// - Output: ProjectDatabaseManager
    /// - What: `open(projectPath:)` with an injectable home directory. The home parameter keeps E13's testable home: the single global database lives at `<home>/.mycoder/mycoder.db` for every project.
    /// - Dependencies: `ProjectDatabaseManager`, `ChatSession.normalizedPath`, `ProjectDatabaseError.invalidProjectPath`, `ObjCBool`, `FileManager.default`, `ProjectDatabaseError.projectDirectoryNotFound`
    package static func open(projectPath: String, homeDirectory: URL) throws -> ProjectDatabaseManager {
        let normalized = ChatSession.normalizedPath(projectPath)
        guard normalized.hasPrefix("/") else {
            throw ProjectDatabaseError.invalidProjectPath
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ProjectDatabaseError.projectDirectoryNotFound(normalized)
        }

        // Директива 2026-11-14: БАЗА ОДНА — все проекты живут в
        // `~/.mycoder/mycoder.db` (в тестах — изолированный временный файл),
        // таблицы разнесены префиксными именами.
        let dbURL = currentDatabaseURL(homeDirectory: homeDirectory)
        let prefix = resolveNamespacePrefix(projectPath: normalized)
        return try openConnection(atFileURL: dbURL, projectPath: normalized, tablePrefix: prefix)
    }

    /// - Input: URL базы, путь проекта, префикс таблиц.
    /// - Output: открытый менеджер базы проекта.
    /// - What: создаёт каталог, открывает соединение и инициализирует схему.
    /// - Dependencies: `FileManager`, `ProjectDatabaseManager`.
    package static func openConnection(atFileURL dbURL: URL, projectPath: String, tablePrefix: String) throws -> ProjectDatabaseManager {
        // Убедиться, что родительская директория единой БД существует
        // (для изолированных home в тестах `~/.mycoder` ещё не создан).
        try FileManager.default.createDirectory(
            at: dbURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let connection = try Connection(dbURL.path)
        connection.busyTimeout = 30.0
        // E21 (plan Раздел 7 п.46): WAL journaling — concurrent readers don't
        // block the writer and the -wal file makes crash recovery trivial.
        try connection.execute("PRAGMA journal_mode=WAL")

        let manager = ProjectDatabaseManager(
            projectPath: projectPath,
            databaseFileURL: dbURL,
            db: connection,
            tablePrefix: tablePrefix
        )
        try manager.createSchema()
        // Директива владельца 2026-11-14: код legacy-миграции удалён
        // полностью. Старые `<project>/.mycoder/project.db` никогда не
        // переносятся и не трогаются; единая база начинается чистой.
        try manager.ensureStableProjectId()
        return manager
    }

    /// - Input: exact registered project root, the already owned connection and its descriptive URL.
    /// - Output: complete project namespace on that connection, without opening another file or pool.
    /// - What: the caller retains the active owner and immediate transaction before pinning the outgoing schema cookie.
    /// - Dependencies: the same schema/identity preparation as actual ProjectUndoManager's later project open.
    static func prepareOwnedDirectNamespace(projectPath: String, on connection: Connection,
                                            databaseFileURL: URL) throws {
        let manager = ProjectDatabaseManager(projectPath: projectPath, databaseFileURL: databaseFileURL,
            db: connection, tablePrefix: resolveNamespacePrefix(projectPath: projectPath))
        try manager.createSchema(callerOwnsTransaction: true)
        try manager.ensureStableProjectId()
    }

    /// Creates an isolated in-memory database for unit tests that don't need
    /// real disk persistence but still want a valid, schema-complete instance.
    /// - Input: `projectPath` — String
    /// - Output: ProjectDatabaseManager
    /// - What: Creates an isolated in-memory database for unit tests that don't need real disk persistence but still want a valid, schema-complete instance.
    /// - Dependencies: `ProjectDatabaseManager`, `Connection`, `ChatSession.normalizedPath`, `ProjectTableNamespace.tablePrefix`, `IdentifierNormalization.projectID`
    package static func createInMemory(projectPath: String) throws -> ProjectDatabaseManager {
        let connection = try Connection(.inMemory)
        let normalized = ChatSession.normalizedPath(projectPath)
        let manager = ProjectDatabaseManager(
            projectPath: normalized,
            databaseFileURL: URL(fileURLWithPath: "/dev/null"),
            db: connection,
            tablePrefix: ProjectTableNamespace.tablePrefix(
                projectID: IdentifierNormalization.projectID(for: normalized)
            )
        )
        try manager.createSchema()
        try manager.ensureStableProjectId()
        return manager
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: обновляет время последнего доступа под lock.
    /// - Dependencies: `accessLock`, `_lastAccessedAt`.
    package func touch() {
        accessLock.lock()
        _lastAccessedAt = Date()
        accessLock.unlock()
    }

    // MARK: - Pool

    private struct PoolKey: Hashable {
        let projectPath: String
        let databasePath: String

        /// - Input: normalized project path and the owner’s home directory.
        /// - Output: pool key for the SQLite file this call will actually open.
        /// - What: keeps equal project paths in distinct database files independent.
        /// - Dependencies: `currentDatabaseURL`, `ChatSession.normalizedPath`.
        init(projectPath: String, homeDirectory: URL) {
            self.projectPath = projectPath
            // On first open the SQLite file and its directory may both be
            // missing. Resolve aliases on the existing prefix before appending
            // those components, so creating the file cannot change the key.
            var prefix = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: homeDirectory)
            var suffix: [String] = []
            while !FileManager.default.fileExists(atPath: prefix.path) {
                let parent = prefix.deletingLastPathComponent()
                guard parent.path != prefix.path else { break }
                suffix.append(prefix.lastPathComponent)
                prefix = parent
            }
            let resolved = URL(fileURLWithPath: ChatSession.normalizedPath(prefix.path))
            self.databasePath = suffix.reversed().reduce(resolved) { $0.appendingPathComponent($1) }.path
        }
    }

    private static let pool = Mutex<[PoolKey: ProjectDatabaseManager]>([:])

    // Foundation on macOS can return the system temporary directory even when
    // the test launcher overrides TMPDIR. Only consulted inside the test runner.
    private static var testTemporaryDirectory: URL {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["MYCODER_TEST_TMP"] ?? environment["TMPDIR"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    /// Returns the pooled manager for `path`, opening and caching a new one
    /// if none exists yet. Safe to call repeatedly with equivalent paths
    /// (trailing slashes, `..` components, etc.) — the pool key is always
    /// the standardized absolute project path together with the database file.
    /// Home used by the no-argument `manager(forProjectPath:)`. Production is
    /// always the real home; under the test runner it is an isolated directory
    /// so a legacy caller that forgot to inject a home cannot open (and block
    /// on) the user's multi-GB database (same seam as `AppActionRouter.homeDirectory`).
    package static var defaultHomeDirectory: URL {
        if TestRunDetector.isRunningTests {
            // Под $TMPDIR, а не /tmp: параллельные процессы тестов
            // (scripts/test-parallel.sh) получают каждый свой TMPDIR
            // и не делят одну SQLite-базу.
            return testTemporaryDirectory
                .appendingPathComponent("mycoder-tests/default-home", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// - Input: путь проекта.
    /// - Output: менеджер БД проекта из пула.
    /// - What: делегирует с домашним каталогом по умолчанию.
    /// - Dependencies: `manager(forProjectPath:homeDirectory:)`, `defaultHomeDirectory`.
    package static func manager(forProjectPath path: String) throws -> ProjectDatabaseManager {
        try manager(forProjectPath: path, homeDirectory: defaultHomeDirectory)
    }

    /// `manager(forProjectPath:)` with an injectable home directory (used by
    /// tests to isolate their scratch database).
    /// - Input: `path` — String, `homeDirectory` — URL
    /// - Output: ProjectDatabaseManager
    /// - What: `manager(forProjectPath:)` with an injectable home directory (used by tests to isolate their scratch database).
    /// - Dependencies: `ProjectDatabaseManager`, `ChatSession.normalizedPath`
    package static func manager(forProjectPath path: String, homeDirectory: URL) throws -> ProjectDatabaseManager {
        let normalized = ChatSession.normalizedPath(path)
        let key = PoolKey(projectPath: normalized, homeDirectory: homeDirectory)
        return try pool.withLock { pool in
            if let existing = pool[key] {
                existing.touch()
                return existing
            }
            let created = try open(projectPath: normalized, homeDirectory: homeDirectory)
            pool[key] = created
            return created
        }
    }

    /// Closes and evicts every pooled connection whose `lastAccessedAt` is
    /// older than `interval` seconds. Intended to be called periodically
    /// (e.g. from a maintenance timer) so long-running sessions with many
    /// open projects don't keep hundreds of file handles alive forever.
    /// - Input: `interval` — TimeInterval, `now` — Date
    /// - Output: нет
    /// - What: Closes and evicts every pooled connection whose `lastAccessedAt` is older than `interval` seconds. Intended to be called periodically (e.g. from a maintenance timer) so long-running sessions with many open projects don't keep hundreds of file handles alive forever.
    /// - Dependencies: `TimeInterval`
    package static func evictIdle(olderThan interval: TimeInterval = 600, now: Date = Date()) {
        pool.withLock { pool in
            for (key, manager) in pool where now.timeIntervalSince(manager.lastAccessedAt) > interval {
                pool.removeValue(forKey: key)
            }
        }
    }

    /// Test/maintenance hook: drops every pooled connection unconditionally.
    /// - Input: нет
    /// - Output: нет
    /// - What: Test/maintenance hook: drops every pooled connection unconditionally.
    /// - Dependencies: нет
    package static func evictAll() {
        pool.withLock { $0.removeAll() }
    }

    /// - Input: `projectPath` and an optional owner `homeDirectory`.
    /// - Output: none.
    /// - What: invalidates only the owner's connection before restore/delete;
    ///   omitting the home evicts this project from every file for broad cleanup.
    /// - Dependencies: `ChatSession.normalizedPath`, `PoolKey`, `pool`.
    package static func evictProject(projectPath: String, homeDirectory: URL? = nil) {
        let normalized = ChatSession.normalizedPath(projectPath)
        if let homeDirectory {
            let key = PoolKey(projectPath: normalized, homeDirectory: homeDirectory)
            _ = pool.withLock { $0.removeValue(forKey: key) }
        } else {
            pool.withLock { pool in
                for key in pool.keys where key.projectPath == normalized {
                    pool.removeValue(forKey: key)
                }
            }
        }
    }

    /// - Input: `projectPath` and an optional owner `homeDirectory`.
    /// - Output: whether the corresponding connection is in the pool.
    /// - What: matches only the owner's file when specified, any owner otherwise.
    /// - Dependencies: `ChatSession.normalizedPath`, `PoolKey`, `pool`.
    package static func isPooled(projectPath: String, homeDirectory: URL? = nil) -> Bool {
        let normalized = ChatSession.normalizedPath(projectPath)
        if let homeDirectory {
            let key = PoolKey(projectPath: normalized, homeDirectory: homeDirectory)
            return pool.withLock { $0[key] != nil }
        }
        return pool.withLock { $0.keys.contains { $0.projectPath == normalized } }
    }
}

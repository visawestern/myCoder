import Foundation
import SQLite
#if canImport(SQLite3)
import SQLite3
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
final class ProjectDatabaseManager {
    static let schemaVersion = 1

    /// Normalized absolute path to the project root this database belongs to.
    let projectPath: String
    /// The single global database file (the same for every project).
    let databaseFileURL: URL
    /// Table-name prefix for this project inside the global database.
    let tablePrefix: String

    let db: Connection
    /// Serializes `lastAccessedAt` mutation/reads: `touch()` runs on the
    /// static pool queue while other threads read the property directly;
    /// an unsynchronized Date write is a data race (audit ARCH-03).
    let accessLock = NSLock()
    var lastAccessedAt: Date {
        accessLock.lock()
        defer { accessLock.unlock() }
        return _lastAccessedAt
    }
    var _lastAccessedAt: Date

    /// Current SQLite journal mode of the connection — "wal" after the E21
    /// setup in `openConnection`. Exposed for diagnostics and the E21 test.
    /// (Stepped via `failableNext` — `.next()` force-unwraps the step error.)
    var journalMode: String? {
        guard let statement = try? db.prepare("PRAGMA journal_mode"),
              let row = try? statement.failableNext(),
              let mode = row[0] as? String else { return nil }
        return mode
    }

    // MARK: - Table Definitions (all names are prefixed with the project's
    // namespace so one global file can host many projects side by side).

    let sessions: Table
    let sessionId = Expression<String>("id")
    let sessionTitle = Expression<String>("title")
    let sessionCreatedAt = Expression<Int64>("created_at")
    let sessionUpdatedAt = Expression<Int64>("updated_at")
    let sessionDirectory = Expression<String>("directory")
    let sessionBranch = Expression<String?>("branch")
    let sessionAgentMode = Expression<String>("agent_mode")
    let sessionModelId = Expression<String?>("model_id")
    let sessionProviderId = Expression<String?>("provider_id")
    let sessionParentId = Expression<String?>("parent_session_id")
    let sessionSubagentStatus = Expression<String?>("subagent_status")
    let sessionIsArchived = Expression<Bool>("is_archived")
    let sessionTokensUsed = Expression<Int64>("tokens_used")
    let sessionCostUsd = Expression<Double>("cost_usd")
    let sessionActiveTimeSeconds = Expression<Int64>("active_time_seconds")
    let sessionMetadata = Expression<String?>("metadata")
    let sessionGoal = Expression<String?>("session_goal")

    let messages: Table
    let messageId = Expression<String>("id")
    let messageSessionId = Expression<String>("session_id")
    let messageRole = Expression<String>("role")
    let messageContent = Expression<String>("content")
    let messageCreatedAt = Expression<Int64>("created_at")
    let messageModelId = Expression<String?>("model_id")
    let messageProviderId = Expression<String?>("provider_id")
    let messagePromptTokens = Expression<Int64?>("prompt_tokens")
    let messageCompletionTokens = Expression<Int64?>("completion_tokens")
    let messageCostUsd = Expression<Double?>("cost_usd")
    let messageReasoning = Expression<String?>("reasoning")
    let messageIsStreaming = Expression<Bool>("is_streaming")
    let messageIsFinished = Expression<Bool>("is_finished")
    let messageParentMessageId = Expression<String?>("parent_message_id")
    let messageEditOfMessageId = Expression<String?>("edit_of_message_id")
    let messageMetadata = Expression<String?>("metadata")

    let messageParts: Table
    let partId = Expression<String>("id")
    let partMessageId = Expression<String>("message_id")
    let partType = Expression<String>("type")
    let partContent = Expression<String?>("content")
    let partToolName = Expression<String?>("tool_name")
    let partToolArgs = Expression<String?>("tool_args")
    let partToolResult = Expression<String?>("tool_result")
    let partToolCallId = Expression<String?>("tool_call_id")
    let partSequenceOrder = Expression<Int64>("sequence_order")

    let toolCalls: Table
    let toolCallId = Expression<String>("id")
    let toolCallMessageId = Expression<String>("message_id")
    let toolCallName = Expression<String>("tool_name")
    let toolCallArguments = Expression<String>("arguments")
    let toolCallResult = Expression<String?>("result")
    let toolCallStatus = Expression<String>("status")
    let toolCallStartedAt = Expression<Int64>("started_at")
    let toolCallCompletedAt = Expression<Int64?>("completed_at")
    let toolCallErrorMessage = Expression<String?>("error_message")
    let toolCallExecutionTimeMs = Expression<Int64?>("execution_time_ms")

    let fileChanges: Table
    let fileChangeId = Expression<String>("id")
    let fileChangeToolCallId = Expression<String>("tool_call_id")
    let fileChangePath = Expression<String>("file_path")
    let fileChangeOperation = Expression<String>("operation")
    let fileChangeContentBefore = Expression<Data?>("content_before_compressed")
    let fileChangeContentAfter = Expression<Data?>("content_after_compressed")
    let fileChangeDiff = Expression<String?>("diff")
    let fileChangeTimestamp = Expression<Int64>("timestamp")

    let undoStack: Table
    let undoId = Expression<String>("id")
    let undoSessionId = Expression<String>("session_id")
    let undoActionType = Expression<String>("action_type")
    let undoTargetPath = Expression<String?>("target_path")
    let undoSnapshotId = Expression<String?>("snapshot_id")
    let undoMetadata = Expression<String?>("metadata")
    let undoCreatedAt = Expression<Int64>("created_at")
    let undoCanUndo = Expression<Bool>("can_undo")

    let requestHistory: Table
    let requestHistoryId = Expression<String>("id")
    let requestHistorySessionId = Expression<String?>("session_id")
    let requestHistoryType = Expression<String>("type")
    let requestHistoryPayload = Expression<String>("payload")
    let requestHistoryCreatedAt = Expression<Int64>("created_at")

    let projectMetadata: Table
    let projectMetadataKey = Expression<String>("key")
    let projectMetadataValue = Expression<String>("value")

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
    func tableName(base: String) -> String {
        "\(tablePrefix)_\(base)"
    }

    /// Opens (creating if needed) the database for the given project path.
    /// The project directory must already exist on disk — this deliberately
    /// refuses to create directories for arbitrary strings so callers can't
    /// litter the filesystem by passing a non-project identifier by mistake.
    static func open(projectPath: String) throws -> ProjectDatabaseManager {
        try open(projectPath: projectPath,
                 homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Path of the SINGLE global database file. Under a test runner with the
    /// real user home, the path points to an isolated temporary file so unit
    /// tests never pollute the real `~/.mycoder/mycoder.db` (same audit
    /// pattern as `DatabaseManager`, audit 2026-09-13). When a caller passes
    /// a custom home (tests, previews), that home is honoured — destructive
    /// integrity tests can then point at their own scratch database.
    static func currentDatabaseURL(homeDirectory: URL) -> URL {
        let realHome = FileManager.default.homeDirectoryForCurrentUser
        if TestRunDetector.isRunningTests, homeDirectory == realHome {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-test-global.db")
        }
        return MyCoderPaths.globalDatabaseURL(homeDirectory: homeDirectory)
    }

    /// Where the project's data lives. Директива 2026-11-14: БАЗА ОДНА —
    /// every project shares `~/.mycoder/mycoder.db`; the per-project
    /// `<project>/.mycoder/project.db` file is gone. `attemptCreate` is
    /// kept for signature compatibility (legacy callers/tests).
    static func resolveDatabaseURL(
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
    static func hasExistingDatabase(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let normalized = ChatSession.normalizedPath(projectPath)
        let globalURL = currentDatabaseURL(homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: globalURL.path),
              let connection = try? Connection(globalURL.path, readonly: true) else {
            return false
        }
        let prefix = resolveNamespacePrefix(projectPath: normalized)
        let probe = "\(prefix)_project_metadata"
        guard let rows = try? connection.prepare(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
            probe
        ) else { return false }
        return rows.makeIterator().next() != nil
    }

    /// URL маркер-файла namespace в служебном каталоге проекта
    /// (`.mycoder/namespace.txt`). Маркер переносится вместе с папкой
    /// проекта при переименовании, поэтому namespace (и stable_id) переживает
    /// перемещение (директива 2026-11-14, «БАЗА ОДНА»).
    static func namespaceMarkerURL(projectPath: String) -> URL {
        MyCoderPaths.projectDataDir(projectPath: projectPath)
            .appendingPathComponent("namespace.txt")
    }

    /// Checks that a marker value is safe to interpolate into table names.
    ///
    /// - Input: raw marker text (already trimmed).
    /// - Output: true only for `p_` followed by 16 lowercase hex digits.
    /// - What: rejects SQL metacharacters, uppercase and wrong-length values
    ///   before the string becomes an SQL identifier.
    /// - Dependencies: none (pure character inspection).
    static func isValidNamespacePrefix(_ value: String) -> Bool {
        guard value.count == 18, value.hasPrefix("p_") else { return false }
        return value.dropFirst(2).utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
    }

    /// Reads the namespace marker: its table prefix and, on the second line,
    /// the project path it was written for. Older markers have one line.
    ///
    /// - Input: project path.
    /// - Output: the prefix and the recorded path, or nil when the marker is
    ///   missing or its prefix is unsafe.
    /// - What: parses `.mycoder/namespace.txt`; a corrupt or hostile prefix
    ///   must never become an SQL identifier.
    /// - Dependencies: `namespaceMarkerURL`, `isValidNamespacePrefix`.
    static func readNamespaceMarker(projectPath: String) -> (prefix: String, recordedPath: String?)? {
        let markerURL = namespaceMarkerURL(projectPath: projectPath)
        guard let text = try? String(contentsOf: markerURL, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\n")
        let prefix = lines[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidNamespacePrefix(prefix) else { return nil }
        let recorded = lines.count > 1
            ? lines[1].trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            : ""
        return (prefix, recorded.isEmpty ? nil : recorded)
    }

    /// Tells a copied folder from a renamed one (audit 2026-12-11, D5).
    ///
    /// - Input: the marker read in this folder and this folder's path.
    /// - Output: true when the marker was written for another folder that
    ///   still exists and still carries the same prefix, i.e. this folder is
    ///   a copy and must not share that project's tables.
    /// - What: a rename leaves no marker at the old path, a copy does.
    /// - Dependencies: `FileManager`, `readNamespaceMarker`.
    static func markerBelongsToAnotherFolder(
        _ marker: (prefix: String, recordedPath: String?),
        projectPath: String
    ) -> Bool {
        guard let recorded = marker.recordedPath, recorded != projectPath else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: recorded, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        return readNamespaceMarker(projectPath: recorded)?.prefix == marker.prefix
    }

    /// Префикс namespace проекта. Если существует маркер
    /// (`.mycoder/namespace.txt`), используется его значение — папка была
    /// переименована, и identity проекта сохраняется. Если маркер записан
    /// для другой папки, которая всё ещё существует с тем же префиксом, это
    /// копия: она получает свой префикс по хэшу пути (D5). Иначе префикс —
    /// хэш канонического пути.
    ///
    /// Вход: путь проекта.
    /// Выход: префикс таблиц (`p_<hex>`).
    /// Зависимости: `readNamespaceMarker`, `markerBelongsToAnotherFolder`,
    /// `ProjectTableNamespace`, `IdentifierNormalization`.
    static func resolveNamespacePrefix(projectPath: String) -> String {
        if let marker = readNamespaceMarker(projectPath: projectPath),
           !markerBelongsToAnotherFolder(marker, projectPath: projectPath) {
            return marker.prefix
        }
        return ProjectTableNamespace.tablePrefix(
            projectID: IdentifierNormalization.projectID(for: projectPath)
        )
    }

    /// Определить префикс namespace и записать маркер «префикс + путь»,
    /// если его нет или он устарел (папку переименовали или скопировали).
    /// Возвращает префикс.
    ///
    /// Вход: путь проекта.
    /// Выход: префикс таблиц.
    /// Зависимости: `resolveNamespacePrefix`, `readNamespaceMarker`.
    static func persistNamespaceMarkerIfNeeded(projectPath: String) -> String {
        let prefix = resolveNamespacePrefix(projectPath: projectPath)
        let current = readNamespaceMarker(projectPath: projectPath)
        if current?.prefix == prefix, current?.recordedPath == projectPath { return prefix }
        let dataDir = MyCoderPaths.projectDataDir(projectPath: projectPath)
        let markerURL = namespaceMarkerURL(projectPath: projectPath)
        if (try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)) != nil {
            try? "\(prefix)\n\(projectPath)\n".write(to: markerURL, atomically: true, encoding: .utf8)
        }
        return prefix
    }

    /// `open(projectPath:)` with an injectable home directory. The home
    /// parameter keeps E13's testable home: the single global database lives
    /// at `<home>/.mycoder/mycoder.db` for every project.
    static func open(projectPath: String, homeDirectory: URL) throws -> ProjectDatabaseManager {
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
        let prefix = persistNamespaceMarkerIfNeeded(projectPath: normalized)
        return try openConnection(atFileURL: dbURL, projectPath: normalized, tablePrefix: prefix)
    }

    static func openConnection(atFileURL dbURL: URL, projectPath: String, tablePrefix: String) throws -> ProjectDatabaseManager {
        // Убедиться, что родительская директория единой БД существует
        // (для изолированных home в тестах `~/.mycoder` ещё не создан).
        try FileManager.default.createDirectory(
            at: dbURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let connection = try Connection(dbURL.path)
        connection.busyTimeout = 5.0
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

    /// Creates an isolated in-memory database for unit tests that don't need
    /// real disk persistence but still want a valid, schema-complete instance.
    static func createInMemory(projectPath: String) throws -> ProjectDatabaseManager {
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

    func touch() {
        accessLock.lock()
        _lastAccessedAt = Date()
        accessLock.unlock()
    }

    // MARK: - Pool

    static let poolQueue = DispatchQueue(label: "com.mimo.projectdb.pool")
    static var pool: [String: ProjectDatabaseManager] = [:]

    /// Returns the pooled manager for `path`, opening and caching a new one
    /// if none exists yet. Safe to call repeatedly with equivalent paths
    /// (trailing slashes, `..` components, etc.) — the pool key is always
    /// the standardized absolute path.
    /// Home used by the no-argument `manager(forProjectPath:)`. Production is
    /// always the real home; under the test runner it is an isolated directory
    /// so a legacy caller that forgot to inject a home cannot open (and block
    /// on) the user's multi-GB database (same seam as `AppActionRouter.homeDirectory`).
    static var defaultHomeDirectory: URL {
        if TestRunDetector.isRunningTests {
            return URL(fileURLWithPath: "/tmp/mycoder-tests/default-home", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static func manager(forProjectPath path: String) throws -> ProjectDatabaseManager {
        try manager(forProjectPath: path, homeDirectory: defaultHomeDirectory)
    }

    /// `manager(forProjectPath:)` with an injectable home directory (used by
    /// tests to isolate their scratch database).
    static func manager(forProjectPath path: String, homeDirectory: URL) throws -> ProjectDatabaseManager {
        let normalized = ChatSession.normalizedPath(path)
        return try poolQueue.sync {
            if let existing = pool[normalized] {
                existing.touch()
                return existing
            }
            let created = try open(projectPath: normalized, homeDirectory: homeDirectory)
            pool[normalized] = created
            return created
        }
    }

    /// Closes and evicts every pooled connection whose `lastAccessedAt` is
    /// older than `interval` seconds. Intended to be called periodically
    /// (e.g. from a maintenance timer) so long-running sessions with many
    /// open projects don't keep hundreds of file handles alive forever.
    static func evictIdle(olderThan interval: TimeInterval = 600, now: Date = Date()) {
        poolQueue.sync {
            for (path, manager) in pool where now.timeIntervalSince(manager.lastAccessedAt) > interval {
                pool.removeValue(forKey: path)
            }
        }
    }

    /// Test/maintenance hook: drops every pooled connection unconditionally.
    static func evictAll() {
        poolQueue.sync { pool.removeAll() }
    }

    /// Drop the pooled connection for one specific project path (used before
    /// restoring a backup, so the restored file is read fresh, not the stale
    /// inode an open handle may still reference).
    static func evictProject(projectPath: String) {
        let normalized = ChatSession.normalizedPath(projectPath)
        _ = poolQueue.sync { pool.removeValue(forKey: normalized) }
    }

    static func isPooled(projectPath: String) -> Bool {
        let normalized = ChatSession.normalizedPath(projectPath)
        return poolQueue.sync { pool[normalized] != nil }
    }
}

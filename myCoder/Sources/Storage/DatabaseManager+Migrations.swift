import Foundation
import Dispatch
import SQLite
import MyCoderCore

extension DatabaseManager {
    // MARK: - Schema Migrations
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: прогоняет недостающие миграции на открытом соединении.
    /// - Dependencies: `db`, `runMigrationsIfNeeded(on:)`.
    package func runMigrationsIfNeeded() throws {
        guard let db else { return }
        try runMigrationsIfNeeded(on: db)
    }

    /// - Input: a single connection owned by the caller during schema setup.
    /// - Output: none; throws on a failed migration.
    /// - What: migrates that connection without consulting the published handle.
    /// - Dependencies: `runMigration`, `ensureLatestSchemaColumns`.
    func runMigrationsIfNeeded(on db: Connection) throws {
        // This entry point also runs during reset and before startup is known
        // to have succeeded. Keep recovery copies here until automatic cleanup
        // can count its retention period from a verified successful launch.

        // Create schema version table
        try db.execute("""
            CREATE TABLE IF NOT EXISTS schema_version (
                version INTEGER PRIMARY KEY,
                migrated_at INTEGER NOT NULL
            );
        """)
        
        // SQLite.swift возвращает INTEGER как Int64: каст `as? Int` был всегда
        // nil, версия читалась вечно нулевой, и гейт миграций был мёртв (F-R5-6).
        let currentVersion = Int((try db.scalar("SELECT COALESCE(MAX(version), 0) FROM schema_version") as? Int64) ?? 0)

        guard currentVersion < Self.schemaVersion else { return }

        if currentVersion == 0 {
            // Fresh database (or a pre-stamp file): createTables() already
            // built the latest shape. Ensure the last columns/tables, then
            // stamp the current version directly — no 1→latest chain and no
            // per-version log spam on every test/reset. Genuinely old stamped
            // databases (1..<latest) take the sequential chain below.
            try ProjectRemoteTargetSchema.requireUninstalled(on: db)
            try backupDatabaseBeforeMigrationIfPossible(label: "v9", on: db)
            try ensureLatestSchemaColumns(on: db)
            // A new wire schema may be introduced only in an authorized fresh
            // bootstrap or numbered migration, after its backup succeeds.
            try OrdinaryWireLedgerSchema.ensure(on: db)
            try OrdinaryCompactionArchiveSchema.ensure(on: db)
            try installRemoteTargetSchemaAndStamp(predecessor: 0, version: Self.schemaVersion, on: db)
            return
        }

        // Run migrations sequentially
        for version in (currentVersion + 1)...Self.schemaVersion {
            if version == 17 {
                try migrateRemoteTargetsV17(on: db)
            } else {
                try runMigration(version, on: db)
                try db.run("INSERT OR IGNORE INTO schema_version (version, migrated_at) VALUES (?, ?)",
                           version, Int64(Date().timeIntervalSince1970))
            }
            AppLog.append("✅ Database migrated to schema version \(version)")
        }
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: creates the prompt-archive meta/fragment/term tables and indexes when missing (idempotent DDL shared by migration 7 and the fresh-database path).
    /// - Dependencies: none.
    private func createPromptArchiveTablesIfNeeded(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS prompt_archive_meta (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                source_url TEXT NOT NULL,
                commit_sha TEXT NOT NULL,
                bundle_sha256 TEXT NOT NULL,
                license TEXT NOT NULL,
                license_notice TEXT NOT NULL,
                fragment_count INTEGER NOT NULL,
                imported_at INTEGER NOT NULL
            )
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS prompt_fragment (
                id TEXT PRIMARY KEY,
                file TEXT NOT NULL,
                category TEXT NOT NULL,
                topic TEXT NOT NULL,
                name TEXT NOT NULL,
                description TEXT NOT NULL,
                cc_version TEXT NOT NULL,
                body TEXT NOT NULL,
                byte_size INTEGER NOT NULL,
                is_template INTEGER NOT NULL
            )
            """)
        try db.execute("""
            CREATE INDEX IF NOT EXISTS prompt_fragment_category
            ON prompt_fragment(category)
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS prompt_fragment_term (
                term TEXT NOT NULL,
                fragment_id TEXT NOT NULL REFERENCES prompt_fragment(id) ON DELETE CASCADE,
                weight INTEGER NOT NULL,
                PRIMARY KEY (term, fragment_id)
            ) WITHOUT ROWID
            """)
        try db.execute("""
            CREATE INDEX IF NOT EXISTS prompt_fragment_term_term
            ON prompt_fragment_term(term)
            """)
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: добавляет ВСЕ колонки/таблицы миграций 2–9 при отсутствии
    ///   (идемпотентно), чтобы и свежая, и старая файловая база без штампа
    ///   (F-ET-10: раньше здесь были только колонки 5/8/9, и старая БД
    ///   помечалась v9 без session_goal/draft_text/session_routes/…).
    /// - Dependencies: `addColumnIfMissing`, `createPromptArchiveTablesIfNeeded`.
    func ensureLatestSchemaColumns(on db: Connection) throws {
        // v2
        try addColumnIfMissing(table: "projects", column: "stable_id", definition: "TEXT", on: db)
        try addColumnIfMissing(table: "projects", column: "auto_import_from_cli", definition: "INTEGER NOT NULL DEFAULT 0", on: db)
        try addColumnIfMissing(table: "sessions", column: "session_goal", definition: "TEXT", on: db)
        // v3
        try addColumnIfMissing(table: "sessions", column: "draft_text", definition: "TEXT", on: db)
        // v4
        try db.run(sessionRoutes.create(ifNotExists: true) { t in
            t.column(sessionRouteSessionId, primaryKey: true)
            t.column(sessionRouteProjectPath)
            t.column(sessionRouteUpdatedAt)
        })
        // v5
        try addColumnIfMissing(table: "sessions", column: "subagent_status", definition: "TEXT", on: db)
        // v6
        try addColumnIfMissing(table: "projects", column: "archived_at", definition: "INTEGER", on: db)
        try addColumnIfMissing(table: "projects", column: "default_provider_id", definition: "TEXT", on: db)
        try addColumnIfMissing(table: "projects", column: "default_model_id", definition: "TEXT", on: db)
        // v7
        try createPromptArchiveTablesIfNeeded(on: db)
        // v8 + v9
        try addColumnIfMissing(table: "sessions", column: "draft_attachments", definition: "TEXT", on: db)
        try addColumnIfMissing(table: "sessions", column: "context_mode", definition: "TEXT", on: db)
        // v10
        try addColumnIfMissing(table: "expected_tasks", column: "defer_trigger", definition: "TEXT", on: db)
        // v11: additive app-wide documentation catalog, initialized atomically.
        try VersionedSkillCatalogSchema.ensure(on: db)
        // v12: separate editorial reference facts, initially empty.
        try VersionedSkillReferenceSchema.ensure(on: db)
        // v13: personal notes never replace a reviewed edition.
        try PersonalSkillNoteSchema.ensure(on: db)
        // v14: separate reversible shelf visibility, no reviewed data mutation.
        try VersionedSkillShelfSchema.ensure(on: db)
        // v15/v16/v17 are deliberately not repaired here: startup also invokes
        // this step after a failed migration. Only a successful migration may
        // install these namespaces; stamped schemas must already verify exactly.
    }

    /// - Input: migration label and the same connection that will change the schema.
    /// - Output: none; the numbered migration step propagates any snapshot failure.
    /// - What: writes a standalone first snapshot, never replaces an existing one.
    /// - Dependencies: MigrationBackupWriter, DatabaseError.migrationBackupFailed.
    package func backupDatabaseBeforeMigrationIfPossible(label: String, on db: Connection) throws {
        guard !isInMemory, !dbPath.isEmpty, dbPath != ":memory:" else { return }
        let source = URL(fileURLWithPath: dbPath)
        let backup = source.appendingPathExtension("pre-\(label)-backup")
        let outcome: MigrationBackupWriter.Outcome
        do {
            outcome = try MigrationBackupWriter.write(from: db, at: source, to: backup)
        } catch {
            throw DatabaseError.migrationBackupFailed(path: backup.path, reason: error.localizedDescription)
        }
        if label == "v17" {
            // Verify both newly published and retained predecessors with their
            // actual v16 stamp and exact wire/archive objects before v17 DDL.
            let deadline = DispatchTime.now().uptimeNanoseconds + MigrationBackupWriter.workBudget
            guard MigrationBackupValidation.canReuseOrdinaryV16Predecessor(backup, deadline: deadline) else {
                throw DatabaseError.migrationBackupFailed(path: backup.path,
                    reason: "Pre-v17 backup is not a verified standalone v16 snapshot")
            }
        }
        if label == "v16", outcome == .alreadyPresent {
            // A consumed v16 backup name is neither a verified source nor
            // authority to install an archive around a damaged v15 ledger.
            let deadline = DispatchTime.now().uptimeNanoseconds + MigrationBackupWriter.workBudget
            guard MigrationBackupValidation.canReuseOrdinaryV15Predecessor(backup, deadline: deadline)
            else {
                throw DatabaseError.migrationBackupFailed(path: backup.path,
                    reason: "Existing pre-v16 backup is not a verified standalone v15 snapshot")
            }
        }
        if label == "v15", outcome == .alreadyPresent {
            // Preservation of an existing name is not backup verification.
            // Reuse only a structurally verified pre-wire SQLite snapshot.
            let deadline = DispatchTime.now().uptimeNanoseconds + MigrationBackupWriter.workBudget
            guard MigrationBackupValidation.canReuseOrdinaryV14Predecessor(backup, deadline: deadline)
            else {
                throw DatabaseError.migrationBackupFailed(path: backup.path,
                    reason: "Existing pre-v15 backup is not a verified standalone v14 snapshot")
            }
        }
    }

    /// - Input: `version` — номер миграции.
    /// - Output: нет.
    /// - What: выполняет switch по версии и создаёт/меняет таблицы.
    /// - Dependencies: `db`, `addColumnIfMissing`.
    private func runMigration(_ version: Int, on db: Connection) throws {
        switch version {
        case 7:
            // Архив промптов Claude Code (Piebald, MIT): таблицы метаданных
            // снапшота, фрагментов и терм-индекс. Только новые таблицы,
            // существующие не трогаются. Перед первой попыткой создаём
            // локальную копию БД рядом с файлом (один раз на файл).
            try backupDatabaseBeforeMigrationIfPossible(label: "v7", on: db)
            try createPromptArchiveTablesIfNeeded(on: db)
        case 1:
            // Initial schema — all tables created in createTables()
            break
        case 2:
            // Registry evolution for the per-project storage + reset-bug
            // fix: `stable_id` survives a project being re-linked at a new
            // path, `auto_import_from_cli` replaces the old "reimport if
            // in-memory sessions look empty" heuristic with an explicit,
            // per-project, default-off opt-in.
            try addColumnIfMissing(table: "projects", column: "stable_id", definition: "TEXT", on: db)
            try addColumnIfMissing(table: "projects", column: "auto_import_from_cli", definition: "INTEGER NOT NULL DEFAULT 0", on: db)
            // Session goal set via /goal, shown in the TopBar (plan Раздел 5 Блок 1 п.10).
            try addColumnIfMissing(table: "sessions", column: "session_goal", definition: "TEXT", on: db)
        case 3:
            // Draft text persistence for sessions (Feature 5: projects don't
            // disappear without messages; store drafts + sent messages).
            try addColumnIfMissing(table: "sessions", column: "draft_text", definition: "TEXT", on: db)
        case 4:
            // Durable session -> project routing so a session opened outside
            // the project's own sidebar still resolves its per-project store.
            try db.run(sessionRoutes.create(ifNotExists: true) { t in
                t.column(sessionRouteSessionId, primaryKey: true)
                t.column(sessionRouteProjectPath)
                t.column(sessionRouteUpdatedAt)
            })
        case 5:
            // Sub-agent chats: parent link (column exists since v1) and the
            // lifecycle status shown in the right panel.
            try addColumnIfMissing(table: "sessions", column: "subagent_status", definition: "TEXT", on: db)
        case 6:
            // Projects are the single source of truth (user directive
            // 2026-10-28): the archived flag and the per-project default
            // provider/model moved out of `~/.mycoder/projects.json` into the
            // `projects` table so Storage/Sidebar/backup read one database.
            try addColumnIfMissing(table: "projects", column: "archived_at", definition: "INTEGER", on: db)
            try addColumnIfMissing(table: "projects", column: "default_provider_id", definition: "TEXT", on: db)
            try addColumnIfMissing(table: "projects", column: "default_model_id", definition: "TEXT", on: db)
        case 8:
            // Черновик чата целиком (директива владельца 2026-12-05): текст
            // уже хранится в draft_text, сюда добавляются вложения
            // (картинки base64 + файлы) JSON-блобом, чтобы написанное в
            // поле ввода переживало даже жёсткое завершение приложения.
            // Локальная копия БД перед миграцией — как в v7.
            try backupDatabaseBeforeMigrationIfPossible(label: "v8", on: db)
            try addColumnIfMissing(table: "sessions", column: "draft_attachments", definition: "TEXT", on: db)
        case 9:
            // Режим контекста на каждый чат (директива владельца 2026-12-05):
            // нормальный/точечный/оркестратор запоминается в строке сессии.
            try backupDatabaseBeforeMigrationIfPossible(label: "v9", on: db)
            try addColumnIfMissing(table: "sessions", column: "context_mode", definition: "TEXT", on: db)
        case 10:
            // Условие отложенной директивы (директива владельца 2026-12-11):
            // задача остаётся в очереди с пометкой обстоятельства отправки.
            try addColumnIfMissing(table: "expected_tasks", column: "defer_trigger", definition: "TEXT", on: db)
        case 11:
            // Local versioned guide metadata and body storage; old chat data is untouched.
            try backupDatabaseBeforeMigrationIfPossible(label: "v11", on: db)
            try VersionedSkillCatalogSchema.ensure(on: db)
        case 12:
            // Separately reviewed notes, no changes to v11 guide editions or selection.
            try backupDatabaseBeforeMigrationIfPossible(label: "v12", on: db)
            try VersionedSkillReferenceSchema.ensure(on: db)
        case 13:
            try backupDatabaseBeforeMigrationIfPossible(label: "v13", on: db)
            try PersonalSkillNoteSchema.ensure(on: db)
        case 14:
            try backupDatabaseBeforeMigrationIfPossible(label: "v14", on: db)
            try VersionedSkillShelfSchema.ensure(on: db)
        case 15:
            // Backup precedes introducing the new exact-attempt schema.
            try backupDatabaseBeforeMigrationIfPossible(label: "v15", on: db)
            try OrdinaryWireLedgerSchema.ensure(on: db)
        case 16:
            // Do not install the archive around missing or weakened v15
            // owner fences, even when an old version stamp says v15.
            try OrdinaryWireLedgerSchema.verify(on: db)
            try backupDatabaseBeforeMigrationIfPossible(label: "v16", on: db)
            try OrdinaryCompactionArchiveSchema.ensure(on: db)
        default:
            break
        }
    }

    /// - Input: таблица, колонка, SQL-определение.
    /// - Output: нет.
    /// - What: читает PRAGMA table_info и добавляет колонку, если её нет.
    /// - Dependencies: `SQLiteSafeQuery`, `db`.
    private func addColumnIfMissing(table: String, column: String, definition: String, on db: Connection) throws {
        let existingColumns = try SQLiteSafeQuery.rows(db.prepare("PRAGMA table_info(\(table))")).compactMap { row -> String? in
            row[1] as? String
        }
        guard !existingColumns.contains(column) else { return }
        try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }
    
    /// Reset database (for testing)
    /// - Input: нет
    /// - Output: нет
    /// - What: Reset database (for testing)
    /// - Dependencies: `DatabaseError.notInitialized`, `DROP`, `TABLE`, `IF`, `EXISTS`
    package func reset() throws {
        try lifecycleLock.withLock { try resetPreparedSchema() }
    }

    /// - Input: the caller's exclusive database lifecycle lock.
    /// - Output: an explicitly reset schema or a propagated error.
    /// - What: prevent host metadata CRUD from interleaving with schema teardown/recreation.
    /// - Dependencies: existing reset sequence and the prepared connection.
    private func resetPreparedSchema() throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try invalidatePreparedReceiptForReset(on: db)
        try db.execute("DROP TABLE IF EXISTS main.versioned_skill_shelf_hidden")
        try db.execute("DROP TABLE IF EXISTS main.versioned_skill_shelf_state")
        try db.execute("DROP TABLE IF EXISTS main.personal_skill_note")
        try VersionedSkillReferenceSchema.dropForExplicitReset(on: db)
        try VersionedSkillCatalogSchema.dropForExplicitReset(on: db)
        // Drop all tables (включая таблицы поздних миграций — иначе reset
        // оставлял маршруты/задачи/архив от удалённых сессий, F-R5-24).
        try db.execute("DROP TABLE IF EXISTS prompt_fragment_term")
        try db.execute("DROP TABLE IF EXISTS prompt_fragment")
        try db.execute("DROP TABLE IF EXISTS prompt_archive_meta")
        try db.execute("DROP TABLE IF EXISTS expected_tasks")
        try db.execute("DROP TABLE IF EXISTS session_routes")
        try db.execute("DROP TABLE IF EXISTS undo_stack")
        try db.execute("DROP TABLE IF EXISTS file_changes")
        try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: db)
        try OrdinaryWireLedgerSchema.dropForExplicitReset(on: db)
        try db.execute("DROP TABLE IF EXISTS tool_calls")
        try db.execute("DROP TABLE IF EXISTS message_parts")
        try db.execute("DROP TABLE IF EXISTS messages")
        try db.execute("DROP TABLE IF EXISTS sessions")
        try ProjectRemoteTargetSchema.dropForExplicitReset(on: db)
        try db.execute("DROP TABLE IF EXISTS projects")
        try db.execute("DROP TABLE IF EXISTS providers")
        try db.execute("DROP TABLE IF EXISTS migration_backup_launch")
        try db.execute("DROP TABLE IF EXISTS schema_version")
        try db.execute("DROP TABLE IF EXISTS messages_fts")
        // Recreate
        try createTables(on: db)
        try createIndexes(on: db)
        try createFTS5Index(on: db)
        try runMigrationsIfNeeded(on: db)
        try publishPreparedReceiptAfterReset(on: db)
    }

    /// Close the live connection and drop it, so the on-disk file is no longer
    /// held by an open handle. Part of the "clear app cache" reset — deleting a
    /// DB file underneath an open connection orphans the inode and makes every
    /// later statement fail with "attempt to write a readonly database" (and,
    /// because SQLite.swift force-unwraps step errors during iteration, that
    /// used to crash the process with SIGILL). After `disconnectForReset`, the
    /// file can be removed cleanly and `reopenAfterReset` builds a fresh one.
    /// - Input: нет
    /// - Output: нет
    /// - What: Close the live connection and drop it, so the on-disk file is no longer held by an open handle. Part of the "clear app cache" reset — deleting a DB file underneath an open connection orphans the inode and makes every later statement fail with "attempt to write a readonly database" (and, because SQLite.swift force-unwraps step errors during iteration, that used to crash the process with SIGILL). After `disconnectForReset`, the file can be removed cleanly and `reopenAfterReset` builds a fresh one.
    /// - Dependencies: нет
    package func disconnectForReset() {
        // SQLite.swift's `Connection` closes the handle in `deinit`, so
        // releasing the strong reference is the supported way to close it.
        lifecycleLock.withLock { db = nil }
    }

    /// Reopen the database after a reset (creates a brand-new empty file at
    /// `dbPath`). No-op-safe when the connection is already gone.
    /// - Input: нет
    /// - Output: нет
    /// - What: Reopen the database after a reset (creates a brand-new empty file at `dbPath`). No-op-safe when the connection is already gone.
    /// - Dependencies: нет
    package func reopenAfterReset() {
        lifecycleLock.withLock {
            guard db == nil else { return }
            openPreparedConnection()
        }
    }

    /// Disconnect, attempt removal of the database and SQLite sidecars,
    /// and reopen using the usual storage preparation.
    /// - Input: none.
    /// - Output: none; throws when the database could not be reopened.
    /// - What: best-effort wipe. A reopened connection alone does not prove
    ///   that every old file was removed.
    /// - Dependencies: wipeAndReopen(observing:).
    package func wipeAndReopen() throws {
        var retries = StorageResetRetryObservation()
        try wipeAndReopen(observing: &retries)
    }

    /// - Input: observer for the existing retry removals.
    /// - Output: none; an unavailable reopened handle still throws.
    /// - What: keeps the existing wipe sequence and records actual unlink
    ///   outcomes even if reopening subsequently fails.
    /// - Dependencies: FileManager, StorageResetRetryObservation, AppLog, openPreparedConnection.
    package func wipeAndReopen(observing retries: inout StorageResetRetryObservation) throws {
        try lifecycleLock.withLock {
            db = nil
            for member in StorageResetDatabaseMember.allCases {
                let path = dbPath + member.rawValue
                // A skipped existence check is not evidence of a completed removal.
                guard FileManager.default.fileExists(atPath: path) else { continue }
                AppLog.attempt("Delete database file \(path)") {
                    do {
                        try FileManager.default.removeItem(atPath: path)
                        retries.recordRemoved(member)
                    } catch {
                        retries.recordFailure(member, error: error)
                        throw error
                    }
                }
            }
            openPreparedConnection()
            guard db != nil else { throw DatabaseError.notInitialized }
        }
    }
    
    // MARK: - Maintenance
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: выполняет VACUUM.
    /// - Dependencies: `db`, `DatabaseError`.
    package func vacuum() throws {
        guard let db = db else { throw DatabaseError.notInitialized }
        try db.execute("VACUUM")
    }
}

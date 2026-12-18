import Foundation
import SQLite
import MyCoderCore

/// Persists one task ledger per session. The ledger is stored as JSON so the
/// shape can grow without a column migration; the row itself is small and read
/// once per send. Tables live in the project's namespace inside the single
/// global database (директива 2026-11-14).
package struct TaskLedgerStore {
    package let db: Connection
    /// Префикс пространства имён проекта (`ProjectTableNamespace.tablePrefix`).
    package let prefix: String

    package init(db: Connection, prefix: String) {
        self.db = db
        self.prefix = prefix
    }

    private var ledgers: Table { Table("\(prefix)_task_ledgers") }
    private static let sessionID = Expression<String>("session_id")
    private static let projectID = Expression<String>("project_id")
    private static let payload = Expression<String>("payload_json")
    private static let updatedAt = Expression<Int64>("updated_at")

    /// Idempotent: an existing project database gains the table on first use.
    /// - Input: `db` — Connection, `prefix` — String
    /// - Output: нет
    /// - What: Idempotent: an existing project database gains the table on first use.
    /// - Dependencies: `Connection`, `Table`
    package static func createSchema(_ db: Connection, prefix: String) throws {
        let ledgers = Table("\(prefix)_task_ledgers")
        try db.run(ledgers.create(ifNotExists: true) { table in
            table.column(sessionID, primaryKey: true)
            table.column(projectID)
            table.column(payload)
            table.column(updatedAt)
        })
        try db.run(ledgers.createIndex(updatedAt, ifNotExists: true))
    }

    /// - Input: `ledger`.
    /// - Output: нет; бросает при ошибке кодирования/БД.
    /// - What: кодирует ledger в JSON и upsert-ит по sessionID.
    /// - Dependencies: `JSONEncoder`, `db`, `ledgers`.
    package func save(_ ledger: TaskLedger) throws {
        let data = try JSONEncoder().encode(ledger)
        guard let json = String(data: data, encoding: .utf8) else {
            throw TaskLedgerStoreError.encodingFailed
        }
        try db.run(ledgers.insert(or: .replace,
                                  Self.sessionID <- ledger.sessionID,
                                  Self.projectID <- ledger.projectPath,
                                  Self.payload <- json,
                                  Self.updatedAt <- ledger.updatedAt))
    }

    /// - Input: id сессии.
    /// - Output: ledger или nil.
    /// - What: читает payload по sessionID и декодирует.
    /// - Dependencies: `db`, `ledgers`, `JSONDecoder`.
    package func load(sessionID ledgerSessionID: String) throws -> TaskLedger? {
        guard let row = try db.pluck(ledgers.filter(Self.sessionID == ledgerSessionID)) else {
            return nil
        }
        guard let data = row[Self.payload].data(using: .utf8) else {
            throw TaskLedgerStoreError.decodingFailed
        }
        do {
            return try JSONDecoder().decode(TaskLedger.self, from: data)
        } catch {
            throw TaskLedgerStoreError.decodingFailed
        }
    }

    @discardableResult
    /// - Input: id сессии.
    /// - Output: true, если запись удалена.
    /// - What: удаляет по sessionID.
    /// - Dependencies: `db`, `ledgers`.
    package func delete(sessionID ledgerSessionID: String) throws -> Bool {
        try db.run(ledgers.filter(Self.sessionID == ledgerSessionID).delete()) > 0
    }

    /// - Input: нет.
    /// - Output: число ledger-записей.
    /// - What: `db.scalar(ledgers.count)`.
    /// - Dependencies: `db`, `ledgers`.
    package func count() throws -> Int {
        try db.scalar(ledgers.count)
    }

    // MARK: - Loading for a send

    /// - Input: путь проекта и id сессии.
    /// - Output: ledger или nil.
    /// - What: открывает БД проекта и читает ledger; пустые входы → nil.
    /// - Dependencies: `ProjectDatabaseManager.manager`, `makeLedgerStore`.
    package static func load(projectPath: String, sessionID: String) throws -> TaskLedger? {
        guard !projectPath.isEmpty, !sessionID.isEmpty else { return nil }
        let manager = try ProjectDatabaseManager.manager(forProjectPath: projectPath)
        return try manager.makeLedgerStore().load(sessionID: sessionID)
    }

    /// - Input: `ledger`.
    /// - Output: нет; бросает без проекта.
    /// - What: открывает БД проекта и сохраняет ledger.
    /// - Dependencies: `ProjectDatabaseManager.manager`, `makeLedgerStore`.
    package static func save(_ ledger: TaskLedger) throws {
        guard !ledger.projectPath.isEmpty else { throw TaskLedgerStoreError.noProject }
        let manager = try ProjectDatabaseManager.manager(forProjectPath: ledger.projectPath)
        try manager.makeLedgerStore().save(ledger)
    }
}

package enum TaskLedgerStoreError: LocalizedError {
    case encodingFailed
    case decodingFailed
    case noProject

    package var errorDescription: String? {
        switch self {
        case .encodingFailed: return "Could not encode the task ledger"
        case .decodingFailed: return "Could not decode the stored task ledger"
        case .noProject: return "The task ledger has no project to live in"
        }
    }
}

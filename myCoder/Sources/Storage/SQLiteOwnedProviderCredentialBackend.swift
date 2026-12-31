import Foundation
import MyCoderCore
import SQLite

/// Explicit backend prototype, bound to an already prepared database receipt.
/// Construction is inert; schema preparation is a separate explicit action.
/// Not connected to existing app constructors or migration. Test bytes are
/// UTF-8, not an encryption claim.
package final class SQLiteOwnedProviderCredentialBackend: ProviderCredentialBackend {
    package enum Failure: Error, Equatable {
        case staleOwner
        case incompatibleSchema
        case invalidStoredValue
        case databaseFailure
    }

    private let database: DatabaseManager
    private let generation: DatabaseStartupReadReceipt

    /// Construct without I/O for one exact prepared database generation.
    package init(database: DatabaseManager, expectedGeneration: DatabaseStartupReadReceipt) {
        self.database = database
        generation = expectedGeneration
    }

    /// Explicitly create an absent table or verify an existing one; no migration
    /// or reading/writing any old preference domain. Existing rows remain intact.
    /// - Input: the existing prepared database receipt captured by this backend.
    /// - Output: none; throws if the owner or schema is unavailable.
    /// - What: Explicitly creates the table if absent and verifies schema without replacing existing values.
    /// - Dependencies: withConnection, SQLite transaction, requireSchema.
    package func prepareTable() throws {
        try withConnection { db in
            try db.transaction(.immediate) {
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS main.provider_credentials_owned_v1 (
                        kind INTEGER NOT NULL CHECK (kind IN (1, 2)),
                        identifier BLOB NOT NULL CHECK (typeof(identifier) = 'blob' AND length(identifier) >= 1),
                        value BLOB NOT NULL CHECK (typeof(value) = 'blob' AND length(value) >= 1),
                        PRIMARY KEY (kind, identifier)
                    ) WITHOUT ROWID
                    """)
                try Self.requireSchema(db)
                try requireOwner(db)
            }
        }
    }

    /// Read one typed byte-exact identifier; absence does not initialize a table.
    /// - Input: typed credential namespace and exact identifier.
    /// - Output: stored value or nil; throws on unavailable owner or malformed data.
    /// - What: Reads the existing table without implicit schema creation.
    /// - Dependencies: withConnection, requireSchema, readValue.
    package func value(kind: ProviderCredentialKind, identifier: String) throws -> String? {
        try withConnection { db in
            try Self.requireSchema(db)
            return try Self.readValue(db, kind: kind, identifier: identifier)
        }
    }

    /// Upsert only the supplied typed identifier in one owner transaction.
    /// - Input: value, typed credential namespace and exact identifier.
    /// - Output: none; throws when mutation or exact verification fails.
    /// - What: Upserts only the requested owner row and verifies the stored bytes in the same transaction.
    /// - Dependencies: withConnection, requireSchema, SQLite transaction, readValue.
    package func store(_ value: String, kind: ProviderCredentialKind, identifier: String) throws {
        try withConnection { db in
            try Self.requireSchema(db)
            try db.transaction(.immediate) {
                try db.run("""
                    INSERT INTO main.provider_credentials_owned_v1(kind, identifier, value)
                    VALUES (?, ?, ?) ON CONFLICT(kind, identifier) DO UPDATE SET value = excluded.value
                    """, kind.rawValue, Self.encode(identifier), Self.encode(value))
                guard db.changes == 1,
                      let stored = try Self.readValue(db, kind: kind, identifier: identifier),
                      stored.utf8.elementsEqual(value.utf8) else { throw Failure.databaseFailure }
                try requireOwner(db)
            }
        }
    }

    /// Remove only the exact typed identifier; deleting an absent key is idempotent.
    /// - Input: typed credential namespace and exact identifier.
    /// - Output: none; throws on unavailable owner or failed deletion.
    /// - What: Deletes only the requested row, verifies absence and treats missing rows as idempotent.
    /// - Dependencies: withConnection, requireSchema, SQLite transaction, readValue.
    package func remove(kind: ProviderCredentialKind, identifier: String) throws {
        try withConnection { db in
            try Self.requireSchema(db)
            try db.transaction(.immediate) {
                try db.run("""
                    DELETE FROM main.provider_credentials_owned_v1 WHERE kind = ? AND identifier = ?
                    """, kind.rawValue, Self.encode(identifier))
                guard try Self.readValue(db, kind: kind, identifier: identifier) == nil else {
                    throw Failure.databaseFailure
                }
                try requireOwner(db)
            }
        }
    }

    /// Enumerate only API-key identifiers, not local passwords or secret values.
    /// - Input: none; uses the current prepared owner.
    /// - Output: exact API-key identifiers; throws on unavailable owner/schema or invalid bytes.
    /// - What: Lists identifiers only from the API-key namespace.
    /// - Dependencies: withConnection, requireSchema, SQLite statement, decode.
    package func apiKeyIdentifiers() throws -> [String] {
        try withConnection { db in
            try Self.requireSchema(db)
            let stmt = try db.prepare("""
                SELECT identifier FROM main.provider_credentials_owned_v1
                WHERE kind = ? ORDER BY identifier
                """, ProviderCredentialKind.apiKey.rawValue)
            var identifiers: [String] = []
            while let row = try stmt.failableNext() {
                identifiers.append(try Self.decode(row[0]))
            }
            return identifiers
        }
    }

    /// Reject a detached or retired connection with a typed, value-free error.
    /// - Input: the exact database connection about to be read or mutated.
    /// - Output: none, or throws staleOwner.
    /// - What: Requires the current prepared connection receipt to match the captured generation.
    /// - Dependencies: DatabaseManager.preparedReceipt.
    private func requireOwner(_ connection: Connection) throws {
        guard database.preparedReceipt(for: connection) == generation else { throw Failure.staleOwner }
    }

    /// Serialize with DB reset/reopen; do not expose underlying SQL errors that
    /// could contain rendered bound credentials. Never fall back to another owner.
    /// - Input: operation for the captured prepared database connection.
    /// - Output: operation value; throws a typed value-free owner or database failure.
    /// - What: Serializes with reset/reopen, rechecks ownership and never leaks underlying SQL errors.
    /// - Dependencies: DatabaseManager.lifecycleLock, requireOwner.
    private func withConnection<Result>(_ operation: (Connection) throws -> Result) throws -> Result {
        try database.lifecycleLock.withLock {
            guard let db = database.db else { throw Failure.staleOwner }
            try requireOwner(db)
            do {
                let result = try operation(db)
                try requireOwner(db)
                return result
            } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure.databaseFailure
            }
        }
    }

    /// Require the explicit table and its exact key/column shape before I/O.
    /// - Input: current prepared SQLite connection.
    /// - Output: none, or throws incompatibleSchema.
    /// - What: Requires existing exact table shape and rejects unexpected triggers before credential I/O.
    /// - Dependencies: SQLite schema and PRAGMA table_info.
    private static func requireSchema(_ db: Connection) throws {
        guard try db.scalar("""
                SELECT type FROM main.sqlite_schema WHERE name = 'provider_credentials_owned_v1' COLLATE BINARY
                """) as? String == "table" else { throw Failure.incompatibleSchema }
        let stmt = try db.prepare("PRAGMA main.table_info(provider_credentials_owned_v1)")
        let expected: [(String, String, Int64)] = [("kind", "INTEGER", 1), ("identifier", "BLOB", 2), ("value", "BLOB", 0)]
        for field in expected {
            guard let row = try stmt.failableNext(), row[1] as? String == field.0,
                  row[2] as? String == field.1, row[3] as? Int64 == 1,
                  row[5] as? Int64 == field.2 else { throw Failure.incompatibleSchema }
        }
        guard try stmt.failableNext() == nil,
              try db.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE type = 'trigger' AND tbl_name = 'provider_credentials_owned_v1'") as? Int64 == 0
        else { throw Failure.incompatibleSchema }
    }

    /// Read one exact existing row without schema changes.
    /// - Input: SQLite connection, typed namespace and exact identifier.
    /// - Output: decoded value or nil for absent row; throws for invalid data.
    /// - What: Reads one exact row without changing schema or other credentials.
    /// - Dependencies: SQLite prepare, encode, decode.
    private static func readValue(_ db: Connection, kind: ProviderCredentialKind,
                                  identifier: String) throws -> String? {
        let stmt = try db.prepare("SELECT value FROM main.provider_credentials_owned_v1 WHERE kind = ? AND identifier = ?",
                                  kind.rawValue, Self.encode(identifier))
        guard let row = try stmt.failableNext() else { return nil }
        return try Self.decode(row[0])
    }

    /// Nonempty framed bytes preserve empty strings, NUL and exact Unicode bytes.
    /// - Input: exact Swift string.
    /// - Output: nonempty UTF-8 byte frame as SQLite Blob.
    /// - What: Keeps empty strings, NUL and decomposed Unicode byte-exact.
    /// - Dependencies: Data/UTF-8 and SQLite Blob.
    private static func encode(_ text: String) -> Blob {
        Blob(bytes: [1] + Array(text.utf8))
    }

    /// Decode only the expected byte frame; do not leak malformed inputs in errors.
    /// - Input: optional SQLite binding containing a framed credential.
    /// - Output: decoded UTF-8 string; throws invalidStoredValue for malformed data.
    /// - What: Validates the byte frame without exposing malformed input in errors.
    /// - Dependencies: SQLite Blob and String UTF-8 decoding.
    private static func decode(_ cell: Binding?) throws -> String {
        guard let blob = cell as? Blob, blob.bytes.first == 1,
              let value = String(bytes: blob.bytes.dropFirst(), encoding: .utf8) else {
            throw Failure.invalidStoredValue
        }
        return value
    }
}

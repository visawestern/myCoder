import Foundation
import MyCoderCore
import SQLite

/// Application-wide, per-command state in the same prepared SQLite database.
/// No UserDefaults import, file-backed shadow state or implicit read repair.
enum CommandDisabledSQLiteStore {
    enum Failure: Error, Equatable { case unavailable, incompatibleSchema, invalidName, failedWrite }

    private static let table = "command_disabled_names_v1"
    private static let marker = "command_disabled_settings_owner_v1"
    private static let markerDefinition = """
        CREATE TABLE command_disabled_settings_owner_v1 (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            edition INTEGER NOT NULL CHECK (edition = 1)
        )
        """
    private static let definition = """
        CREATE TABLE command_disabled_names_v1 (
            name BLOB PRIMARY KEY NOT NULL CHECK (typeof(name) = 'blob' AND length(name) > 0)
        ) WITHOUT ROWID
        """

    /// - Input: an explicitly prepared startup/reset connection.
    /// - Output: exact verified settings table, with an empty first-use default.
    /// - What: reads installed metadata without a writer reservation; rechecks first install before DDL.
    /// - Dependencies: deferred/immediate SQLite transactions, firstInstallNeeded, verify.
    static func prepare(on db: Connection) throws {
        var firstInstall = false
        try db.transaction(.deferred) {
            firstInstall = try firstInstallNeeded(on: db)
            if !firstInstall { try verify(on: db) }
        }
        guard firstInstall else { return }
        try db.transaction(.immediate) {
            // Recheck the entire namespace under the writer reservation.
            // Another connection may have installed it since the first read.
            if try firstInstallNeeded(on: db) {
                try db.execute(markerDefinition.replacingOccurrences(of: "CREATE TABLE ", with: "CREATE TABLE main."))
                try db.run("INSERT INTO main.command_disabled_settings_owner_v1(id,edition) VALUES (1,1)")
                try db.execute(definition.replacingOccurrences(of: "CREATE TABLE ", with: "CREATE TABLE main."))
            }
            try verify(on: db)
        }
    }

    /// - Input: caller's retained read or write transaction.
    /// - Output: true only when both owned namespaces are wholly absent.
    /// - What: partial installation is never a default; subsequent verification must refuse it.
    /// - Dependencies: main/temp exact SQLite catalogs.
    private static func firstInstallNeeded(on db: Connection) throws -> Bool {
        guard try objectCount(db, schema: "main", name: table) == 0,
              try objectCount(db, schema: "main", name: marker) == 0 else { return false }
        guard try objectCount(db, schema: "temp", name: table) == 0,
              try objectCount(db, schema: "temp", name: marker) == 0
        else { throw Failure.incompatibleSchema }
        return true
    }

    /// - Input: exact existing connection schema.
    /// - Output: success only for the sole expected main table and no temp shadow.
    /// - What: rejects malformed definitions, private-prefix triggers and ambiguous objects.
    /// - Dependencies: sqlite_schema and exact DDL.
    private static func verify(on db: Connection) throws {
        try verifyObject(db, name: table, definition: definition)
        try verifyObject(db, name: marker, definition: markerDefinition)
        guard try db.scalar("SELECT edition FROM main.command_disabled_settings_owner_v1 WHERE id=1") as? Int64 == 1,
              try db.scalar("SELECT COUNT(*) FROM main.command_disabled_settings_owner_v1") as? Int64 == 1
        else { throw Failure.incompatibleSchema }
    }

    /// - Input: one exact required settings namespace and its DDL.
    /// - Output: success only for its unchanged main schema and no shadow.
    /// - What: separately verifies marker and data table without modifying either.
    /// - Dependencies: SQLite schema catalog.
    private static func verifyObject(_ db: Connection, name: String, definition: String) throws {
        guard try objectCount(db, schema: "main", name: name) == 1,
              try objectCount(db, schema: "temp", name: name) == 0,
              let sql = try db.scalar("""
                  SELECT sql FROM main.sqlite_schema
                  WHERE type='table' AND name=? COLLATE BINARY AND tbl_name=? COLLATE BINARY
                  """, name, name) as? String,
              sql.utf8.elementsEqual(definition.utf8) else { throw Failure.incompatibleSchema }
    }

    /// - Input: existing SQL connection and a fixed schema namespace.
    /// - Output: count of any table/index/view/trigger using the owned name.
    /// - What: detects both same-name shadows and triggers targeting this table.
    /// - Dependencies: sqlite_schema.
    private static func objectCount(_ db: Connection, schema: String, name: String) throws -> Int64 {
        guard ["main", "temp"].contains(schema),
              let count = try db.scalar("""
                  SELECT COUNT(*) FROM \(schema).sqlite_schema
                  WHERE name=? COLLATE NOCASE OR tbl_name=? COLLATE NOCASE
                  """, name, name) as? Int64 else { throw Failure.incompatibleSchema }
        return count
    }

    /// - Input: verified command settings connection.
    /// - Output: byte-exact disabled filenames, never a missing-table fallback.
    /// - What: reads the fixed list without modifying schema or importing preferences.
    /// - Dependencies: verify and SQLite BLOB.
    static func names(on db: Connection) throws -> [String] {
        var result: [String] = []
        try db.transaction(.deferred) {
            try verify(on: db)
            let statement = try db.prepare("SELECT name FROM main.command_disabled_names_v1 ORDER BY name")
            while let row = try statement.failableNext() {
                guard let blob = row[0] as? Blob, let name = String(bytes: blob.bytes, encoding: .utf8),
                      !name.isEmpty, blob.bytes.elementsEqual(name.utf8) else { throw Failure.invalidName }
                result.append(name)
            }
        }
        return result
    }

    /// - Input: exact filename and optional desired disabled flag.
    /// - Output: the committed disabled state (nil requested means toggle).
    /// - What: one immediate read/write/readback transaction, not a whole-list replacement.
    /// - Dependencies: verify, per-key existence and owner validation.
    static func mutate(on db: Connection, name: String, disabled: Bool?,
                       requireOwner: () throws -> Void) throws -> Bool {
        guard !name.isEmpty else { throw Failure.invalidName }
        let key = Blob(bytes: Array(name.utf8))
        var committed: Bool?
        try db.transaction(.immediate) {
            try requireOwner()
            try verify(on: db)
            let desired: Bool
            if let disabled { desired = disabled }
            else { desired = try !exists(db, key: key) }
            if desired {
                try db.run("INSERT OR IGNORE INTO main.command_disabled_names_v1(name) VALUES (?)", key)
            } else {
                try db.run("DELETE FROM main.command_disabled_names_v1 WHERE name=?", key)
            }
            guard try exists(db, key: key) == desired else { throw Failure.failedWrite }
            try requireOwner()
            committed = desired
        }
        guard let committed else { throw Failure.failedWrite }
        return committed
    }

    /// - Input: the exact command keys, owner check and bounded filesystem callback.
    /// - Output: file update with a durable disabled destination during a rename.
    /// - What: commit the deny gate first; hold a fresh SQLite writer reservation through
    ///   file I/O and any final enable. A refused file/SQL operation leaves the gate disabled.
    /// - Dependencies: verify, existence checks and explicit transactions.
    static func performFileUpdate(on db: Connection, old: Blob, new: Blob,
        requireOwner: () throws -> Void, fileUpdate: () throws -> Void) throws {
        if old.bytes == new.bytes {
            try db.transaction(.immediate) {
                try requireOwner()
                try verify(on: db)
                try fileUpdate()
                try requireOwner()
            }
            return
        }
        var retainDisabled = false
        try db.transaction(.immediate) {
            try requireOwner()
            try verify(on: db)
            let sourceDisabled = try exists(db, key: old)
            let destinationDisabled = try exists(db, key: new)
            retainDisabled = sourceDisabled || destinationDisabled
            try db.run("INSERT OR IGNORE INTO main.command_disabled_names_v1(name) VALUES (?)", new)
            guard try exists(db, key: new) else { throw Failure.failedWrite }
            try requireOwner()
        }
        // Other readers can now observe the committed deny gate; independent
        // SQLite writers cannot override it during the actual file update.
        try db.transaction(.immediate) {
            try requireOwner()
            try verify(on: db)
            guard try exists(db, key: new) else { throw Failure.failedWrite }
            if try exists(db, key: old) { retainDisabled = true }
            try fileUpdate()
            // The callback proved the original filename is now absent. Only
            // a committed physical rename may retire its obsolete old flag.
            try db.run("DELETE FROM main.command_disabled_names_v1 WHERE name=?", old)
            if !retainDisabled {
                try db.run("DELETE FROM main.command_disabled_names_v1 WHERE name=?", new)
            }
            guard try !exists(db, key: old), try exists(db, key: new) == retainDisabled else { throw Failure.failedWrite }
            try requireOwner()
        }
    }

    /// - Input: an exact UTF-8 BLOB command key.
    /// - Output: whether that key is present.
    /// - What: uses binary identity, no Unicode-equivalent substitution.
    /// - Dependencies: SQLite bound statement.
    private static func exists(_ db: Connection, key: Blob) throws -> Bool {
        try db.scalar("SELECT 1 FROM main.command_disabled_names_v1 WHERE name=?", key) != nil
    }
}

extension DatabaseManager {
    /// - Input: the original startup generation of this app DB.
    /// - Output: its current persisted disabled command list.
    /// - What: serializes with reset and refuses a retired/missing schema.
    /// - Dependencies: withCommandDisabledOwner, names.
    package func commandDisabledNames(expectedGeneration: DatabaseStartupReadReceipt) throws -> [String] {
        try withCommandDisabledOwner(expectedGeneration) { connection in
            try CommandDisabledSQLiteStore.names(on: connection)
        }
    }

    /// - Input: the original startup generation, exact filename and target state; nil toggles.
    /// - Output: the committed disabled flag.
    /// - What: one per-command durable mutation under the original owner.
    /// - Dependencies: withCommandDisabledOwner, mutate.
    package func changeCommandDisabled(name: String, disabled: Bool?,
                                       expectedGeneration: DatabaseStartupReadReceipt) throws -> Bool {
        try withCommandDisabledOwner(expectedGeneration) { connection in
            try CommandDisabledSQLiteStore.mutate(on: connection, name: name, disabled: disabled) {
                guard self.preparedReceipt(for: connection) == expectedGeneration
                else { throw CommandDisabledSQLiteStore.Failure.unavailable }
            }
        }
    }

    /// - Input: exact old/new filenames and one bounded synchronous owned file update.
    /// - Output: actual file update with a committed disabled destination before any rename.
    /// - What: serialize the supported app's state changes/reset through the file operation;
    ///   retain a conservative disabled name if the file update or final state write fails.
    ///   The callback must only perform file I/O, never reenter this database.
    /// - Dependencies: lifecycleLock, exact generation, per-name committed mutations.
    package func performOwnedCommandFileUpdate(from old: String, to new: String,
        expectedGeneration: DatabaseStartupReadReceipt, fileUpdate: () throws -> Void) throws {
        guard !old.isEmpty, !new.isEmpty, !old.utf8.contains(0), !new.utf8.contains(0) else {
            throw CommandDisabledSQLiteStore.Failure.invalidName
        }
        try withCommandDisabledOwner(expectedGeneration) { connection in
            try CommandDisabledSQLiteStore.performFileUpdate(on: connection,
                old: Blob(bytes: Array(old.utf8)), new: Blob(bytes: Array(new.utf8)), requireOwner: {
                    guard self.preparedReceipt(for: connection) == expectedGeneration else {
                        throw CommandDisabledSQLiteStore.Failure.unavailable
                    }
                }, fileUpdate: fileUpdate)
        }
    }

    /// - Input: one exact prepared generation and its bounded SQL operation.
    /// - Output: operation result only while the original connection remains current.
    /// - What: prevents lifecycle reset/reopen from borrowing a stale settings handle.
    /// - Dependencies: lifecycleLock, preparedReceipt.
    private func withCommandDisabledOwner<T>(_ generation: DatabaseStartupReadReceipt,
                                             _ body: (Connection) throws -> T) throws -> T {
        try lifecycleLock.withLock {
            guard let connection = db, preparedReceipt(for: connection) == generation
            else { throw CommandDisabledSQLiteStore.Failure.unavailable }
            let value = try body(connection)
            guard preparedReceipt(for: connection) == generation
            else { throw CommandDisabledSQLiteStore.Failure.unavailable }
            return value
        }
    }
}

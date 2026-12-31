import SQLite

/// A denial-only witness for a prepared connection and its current schema.
/// Full reset rotates the prepared generation; the schema cookie also
/// detects other schema changes that need not replace the connection.
package struct LocalCommandStorageStamp: Equatable, Sendable {
    package let generation: DatabaseStartupReadReceipt
    package let schemaVersion: Int64
}

extension DatabaseManager {
    /// - Input: the expected prepared connection generation.
    /// - Output: the matching live schema stamp, or nil on reset, mismatch, or read failure.
    /// - What: read SQLite's schema cookie; never create tables, touch messages, or grant a write.
    /// - Dependencies: preparedReceipt and the exact SQLite connection.
    package func localCommandStorageStamp(expectedGeneration: DatabaseStartupReadReceipt) -> LocalCommandStorageStamp? {
        guard let connection = db else { return nil }
        return localCommandStorageStamp(on: connection, expectedGeneration: expectedGeneration)
    }

    /// - Input: one already captured connection and expected prepared generation.
    /// - Output: nil after replacement, failed read, or changed generation.
    /// - What: compare the exact connection before and after the scalar read.
    /// - Dependencies: SQLite PRAGMA schema_version and preparedReceipt.
    func localCommandStorageStamp(on connection: Connection,
                                  expectedGeneration: DatabaseStartupReadReceipt) -> LocalCommandStorageStamp? {
        guard preparedReceipt(for: connection) == expectedGeneration else { return nil }
        do {
            guard let cookie = try connection.scalar("PRAGMA schema_version") as? Int64,
                  preparedReceipt(for: connection) == expectedGeneration else { return nil }
            return LocalCommandStorageStamp(generation: expectedGeneration, schemaVersion: cookie)
        } catch {
            return nil
        }
    }
}

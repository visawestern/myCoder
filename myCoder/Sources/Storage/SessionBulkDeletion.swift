import SQLite

/// One storage scope at a time: never leave deleted children of a kept chat.
enum SessionBulkDeletion {
    enum Failure: Error {
        case sessionNotDeleted
    }

    /// - Input: owning connection, the requested selection, its ID column and the existing cascade.
    /// - Output: number of session rows actually committed.
    /// - What: takes the writer slot before selecting IDs, rechecks the
    ///   original condition before touching children, and uses that same
    ///   condition for the final session delete. Any late failure is atomic.
    /// - Dependencies: SQLite immediate transaction, SQLiteSafeQuery.
    static func run(
        on db: Connection, eligible: Table, idColumn: SQLite.Expression<String>,
        delete: (String, Table) throws -> Bool
    ) throws -> Int {
        var deleted = 0
        try db.transaction(.immediate) {
            let ids = try SQLiteSafeQuery.rows(
                db.prepareRowIterator(eligible.select(idColumn).order(idColumn.asc))
            ).map { $0[idColumn] }
            for id in ids {
                let row = eligible.filter(idColumn == id)
                guard try db.scalar(row.count) > 0 else { continue }
                guard try delete(id, row) else { throw Failure.sessionNotDeleted }
                deleted += 1
            }
        }
        return deleted
    }
}

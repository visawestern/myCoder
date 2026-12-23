import MyCoderCore
import SQLite

/// Optional additive UI metadata, not part of the required history schema.
/// Deliberately leaves the v10 stamp untouched: older releases still
/// verify and open the chat store, ignoring this table. A fresh table starts
/// with app-defined defaults only.
enum InterfaceLayoutSQLiteStore {
    enum Failure: Error, Equatable {
        case missingRow
        case invalidStoredWidth
        case incompatibleSchema
        case invalidInputWidth
    }

    /// - Input: one app DB connection.
    /// - Output: nil only when the layout table or singleton row is absent.
    /// - What: distinguishes first initialization from a failed read without writing.
    /// - Dependencies: SQLite schema catalog and the fixed layout row.
    static func readIfPresent(on db: Connection) throws -> InterfaceLayoutPreferences? {
        guard let schemaType = try db.scalar("""
            SELECT type FROM main.sqlite_schema
            WHERE name = 'interface_layout' COLLATE NOCASE AND type IN ('table', 'view', 'index')
            """) else { return nil }
        guard schemaType as? String == "table" else { throw Failure.incompatibleSchema }
        return try read(on: db)
    }

    /// - Input: one app DB connection.
    /// - Output: the stored or newly initialized snapshot.
    /// - What: makes the first initialization atomic; never overwrites a committed row.
    /// - Dependencies: SQLite transaction and bound statements.
    static func loadOrInitialize(on db: Connection) throws -> InterfaceLayoutPreferences {
        if let stored = try readIfPresent(on: db) {
            return stored
        }
        var result: InterfaceLayoutPreferences?
        try db.transaction(.immediate) {
            try db.execute("""
                CREATE TABLE IF NOT EXISTS main.interface_layout (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    sidebar_width REAL NOT NULL CHECK (
                        sidebar_width BETWEEN \(InterfaceLayoutPreferences.sidebarMinWidth)
                        AND \(InterfaceLayoutPreferences.sidebarMaxWidth)
                    ),
                    chat_console_width REAL NOT NULL CHECK (
                        chat_console_width BETWEEN \(InterfaceLayoutPreferences.consoleMinWidth)
                        AND \(InterfaceLayoutPreferences.consoleMaxWidth)
                    )
                )
                """)
            if let stored = try read(on: db) {
                result = stored
            } else {
                let initial = InterfaceLayoutPreferences.defaults
                try db.run("""
                    INSERT INTO main.interface_layout(id, sidebar_width, chat_console_width) VALUES (1, ?, ?)
                    """, initial.sidebarWidth, initial.chatConsoleWidth)
                result = try read(on: db)
                guard result != nil else { throw Failure.missingRow }
            }
        }
        guard let result else { throw Failure.missingRow }
        return result
    }

    /// - Input: a connection with an initialized layout, a width field and a finite proposal.
    /// - Output: the whole committed snapshot.
    /// - What: updates only the changed column; a stale panel cannot replace the sibling width.
    /// - Dependencies: SQLite transaction, `InterfaceLayoutPreferences`.
    static func update(
        on db: Connection,
        _ field: InterfaceLayoutWidthField,
        width: Double
    ) throws -> InterfaceLayoutPreferences {
        guard width.isFinite else { throw Failure.invalidInputWidth }
        let value = InterfaceLayoutPreferences(sidebarWidth: width, chatConsoleWidth: width)
        var result: InterfaceLayoutPreferences?
        try db.transaction(.immediate) {
            switch field {
            case .sidebar:
                try db.run("UPDATE main.interface_layout SET sidebar_width = ? WHERE id = 1", value.sidebarWidth)
            case .chatConsole:
                try db.run("UPDATE main.interface_layout SET chat_console_width = ? WHERE id = 1", value.chatConsoleWidth)
            }
            result = try read(on: db)
            guard result != nil else { throw Failure.missingRow }
        }
        guard let result else { throw Failure.missingRow }
        return result
    }

    /// - Input: a connection with the layout table.
    /// - Output: nil for an absent row; throws for an invalid stored value.
    /// - What: reads one row without force unwrapping SQLite bindings.
    /// - Dependencies: SQLite.swift `Statement.failableNext`.
    private static func read(on db: Connection) throws -> InterfaceLayoutPreferences? {
        let statement = try db.prepare("""
            SELECT sidebar_width, chat_console_width FROM main.interface_layout WHERE id = 1
            """)
        guard let row = try statement.failableNext() else { return nil }
        guard let sidebar = row[0] as? Double, let console = row[1] as? Double else {
            throw Failure.invalidStoredWidth
        }
        let snapshot = InterfaceLayoutPreferences(sidebarWidth: sidebar, chatConsoleWidth: console)
        guard snapshot.sidebarWidth == sidebar, snapshot.chatConsoleWidth == console else {
            throw Failure.invalidStoredWidth
        }
        return snapshot
    }
}

extension DatabaseManager {
    /// - Input: the owning database manager, already initialized by the app.
    /// - Output: the persisted layout when present, or nil on first initialization.
    /// - What: reads the optional layout without initializing a missing row.
    /// - Dependencies: `InterfaceLayoutSQLiteStore`.
    package func readInterfaceLayoutIfPresent() throws -> InterfaceLayoutPreferences? {
        guard let db else { throw DatabaseError.notInitialized }
        return try InterfaceLayoutSQLiteStore.readIfPresent(on: db)
    }

    /// - Input: the owning database manager.
    /// - Output: snapshot in the owning app database.
    /// - What: initializes the two ordinary widths once, solely in SQLite.
    /// - Dependencies: `InterfaceLayoutSQLiteStore`.
    package func loadOrInitializeInterfaceLayout() throws -> InterfaceLayoutPreferences {
        guard let db else { throw DatabaseError.notInitialized }
        return try InterfaceLayoutSQLiteStore.loadOrInitialize(on: db)
    }

    /// - Input: one field and its proposed width.
    /// - Output: the committed pair in the owning app database.
    /// - What: changes only the selected field after the first initialization.
    /// - Dependencies: `InterfaceLayoutSQLiteStore`.
    package func updateInterfaceLayout(_ field: InterfaceLayoutWidthField, width: Double) throws
        -> InterfaceLayoutPreferences {
        guard let db else { throw DatabaseError.notInitialized }
        return try InterfaceLayoutSQLiteStore.update(on: db, field, width: width)
    }
}

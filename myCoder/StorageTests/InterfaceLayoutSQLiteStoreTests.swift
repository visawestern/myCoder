import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Interface layout in the app database")
struct InterfaceLayoutSQLiteStoreTests {
    @Test("fresh layout uses app defaults and each owned database is isolated")
    func initializationIsIdempotentAndIsolated() throws {
        let primary = DatabaseManager.createInMemory()
        let secondary = DatabaseManager.createInMemory()
        #expect(try primary.readInterfaceLayoutIfPresent() == nil)
        #expect(try secondary.readInterfaceLayoutIfPresent() == nil)
        #expect(try primary.loadOrInitializeInterfaceLayout() == .defaults)
        let updated = try primary.updateInterfaceLayout(.sidebar, width: 305)
        #expect(try primary.readInterfaceLayoutIfPresent() == updated)
        #expect(try primary.loadOrInitializeInterfaceLayout() == updated)
        #expect(try secondary.readInterfaceLayoutIfPresent() == nil)
        #expect(try secondary.loadOrInitializeInterfaceLayout() == .defaults)
    }

    @Test("each commit validates its field without rewriting the sibling width")
    func updatesDoNotOverwriteSibling() throws {
        let manager = DatabaseManager.createInMemory()
        _ = try manager.loadOrInitializeInterfaceLayout()
        let first = try manager.updateInterfaceLayout(.chatConsole, width: 900)
        #expect(first.chatConsoleWidth == 760)
        let second = try manager.updateInterfaceLayout(.sidebar, width: 90)
        #expect(second.sidebarWidth == 200)
        #expect(second.chatConsoleWidth == 760)
        #expect(try manager.loadOrInitializeInterfaceLayout() == second)

        #expect(throws: InterfaceLayoutSQLiteStore.Failure.invalidInputWidth) {
            try manager.updateInterfaceLayout(.chatConsole, width: .nan)
        }
        #expect(try manager.loadOrInitializeInterfaceLayout() == second)
    }

    @Test("first initialization and subsequent reads leave the required v10 stamp untouched")
    func additiveSchemaPreservesVersion() throws {
        let (directory, path) = try temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try Connection(path)
        try db.run("CREATE TABLE schema_version (version INTEGER PRIMARY KEY)")
        try db.run("INSERT INTO schema_version VALUES (10)")
        #expect(try InterfaceLayoutSQLiteStore.loadOrInitialize(on: db) == .defaults)
        let updated = try InterfaceLayoutSQLiteStore.update(on: db, .chatConsole, width: 500)
        let reopened = try Connection(path, readonly: true)
        #expect(try reopened.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 10)
        #expect(try InterfaceLayoutSQLiteStore.loadOrInitialize(on: reopened) == updated)
    }

    @Test("a failed first initialization leaves the existing database unchanged")
    func unavailableStoreDoesNotInitialize() throws {
        let (directory, path) = try temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try Connection(path)
        try db.run("CREATE TABLE schema_version (version INTEGER PRIMARY KEY)")
        try db.run("INSERT INTO schema_version VALUES (10)")
        let readonly = try Connection(path, readonly: true)
        #expect(throws: (any Error).self) {
            try InterfaceLayoutSQLiteStore.loadOrInitialize(on: readonly)
        }
        #expect(try db.scalar("SELECT 1 FROM sqlite_schema WHERE name = 'interface_layout'") == nil)
        #expect(try db.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 10)
    }

    @Test("a corrupt stored sibling aborts the update and preserves both prior widths")
    func malformedWidthRollsBackUpdate() throws {
        let db = try Connection(.inMemory)
        try db.run("""
            CREATE TABLE interface_layout (id INTEGER PRIMARY KEY, sidebar_width REAL, chat_console_width REAL)
            """)
        #expect(try InterfaceLayoutSQLiteStore.readIfPresent(on: db) == nil)
        try db.run("INSERT INTO interface_layout VALUES (1, 300.0, 900.0)")

        #expect(throws: InterfaceLayoutSQLiteStore.Failure.invalidStoredWidth) {
            try InterfaceLayoutSQLiteStore.readIfPresent(on: db)
        }
        #expect(throws: InterfaceLayoutSQLiteStore.Failure.invalidStoredWidth) {
            try InterfaceLayoutSQLiteStore.loadOrInitialize(on: db)
        }
        #expect(throws: InterfaceLayoutSQLiteStore.Failure.invalidStoredWidth) {
            try InterfaceLayoutSQLiteStore.update(on: db, .sidebar, width: 310)
        }
        #expect(try db.scalar("SELECT sidebar_width FROM interface_layout WHERE id = 1") as? Double == 300)
        #expect(try db.scalar("SELECT chat_console_width FROM interface_layout WHERE id = 1") as? Double == 900)
    }

    @Test("the presence probe distinguishes an incompatible layout schema from first initialization")
    func malformedColumnsAreLeftUntouched() throws {
        let db = try Connection(.inMemory)
        try db.run("CREATE TABLE interface_layout (id INTEGER PRIMARY KEY, sidebar_width REAL)")
        try db.run("INSERT INTO interface_layout VALUES (1, 301.0)")
        let originalSchema = try db.scalar("SELECT sql FROM sqlite_schema WHERE name = 'interface_layout'") as? String
        #expect(throws: (any Error).self) {
            try InterfaceLayoutSQLiteStore.readIfPresent(on: db)
        }
        #expect(throws: (any Error).self) {
            try InterfaceLayoutSQLiteStore.loadOrInitialize(on: db)
        }
        #expect(throws: (any Error).self) {
            try InterfaceLayoutSQLiteStore.update(on: db, .sidebar, width: 310)
        }
        #expect(try db.scalar("SELECT sql FROM sqlite_schema WHERE name = 'interface_layout'") as? String == originalSchema)
        #expect(try db.scalar("SELECT sidebar_width FROM interface_layout WHERE id = 1") as? Double == 301)
    }

    @Test("a conflicting view is not mistaken for an uninitialized layout table")
    func conflictingViewDoesNotTriggerImport() throws {
        let db = try Connection(.inMemory)
        try db.run("CREATE VIEW Interface_Layout AS SELECT 1 AS id, 300.0 AS sidebar_width, 400.0 AS chat_console_width")
        #expect(throws: InterfaceLayoutSQLiteStore.Failure.incompatibleSchema) {
            try InterfaceLayoutSQLiteStore.readIfPresent(on: db)
        }
        #expect(throws: InterfaceLayoutSQLiteStore.Failure.incompatibleSchema) {
            try InterfaceLayoutSQLiteStore.loadOrInitialize(on: db)
        }
        #expect(try db.scalar("SELECT type FROM sqlite_schema WHERE name = 'Interface_Layout'") as? String == "view")
    }

    @Test("temporary objects cannot shadow or receive the app database widths")
    func temporaryShadowIsNeverUsed() throws {
        let db = try Connection(.inMemory)
        try db.run("""
            CREATE TEMP TABLE interface_layout (id INTEGER PRIMARY KEY, sidebar_width REAL, chat_console_width REAL)
            """)
        try db.run("INSERT INTO temp.interface_layout VALUES (1, 300.0, 400.0)")
        #expect(try InterfaceLayoutSQLiteStore.readIfPresent(on: db) == nil)
        #expect(try InterfaceLayoutSQLiteStore.loadOrInitialize(on: db) == .defaults)
        _ = try InterfaceLayoutSQLiteStore.update(on: db, .sidebar, width: 310)
        #expect(try db.scalar("SELECT sidebar_width FROM temp.interface_layout WHERE id = 1") as? Double == 300)
        #expect(try InterfaceLayoutSQLiteStore.readIfPresent(on: db)?.sidebarWidth == 310)
    }

    @Test("simultaneous initializations converge on one persisted row")
    func simultaneousInitialization() async throws {
        let (directory, path) = try temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshots = try await withThrowingTaskGroup(of: InterfaceLayoutPreferences.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    let db = try Connection(path)
                    db.busyTimeout = 3
                    return try InterfaceLayoutSQLiteStore.loadOrInitialize(on: db)
                }
            }
            var results: [InterfaceLayoutPreferences] = []
            for try await result in group { results.append(result) }
            return results
        }
        #expect(snapshots == [.defaults, .defaults])
        let db = try Connection(path, readonly: true)
        #expect(try db.scalar("SELECT COUNT(*) FROM interface_layout") as? Int64 == 1)
    }

    private func temporaryDatabase() throws -> (URL, String) {
        let directory = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mycoder-interface-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, directory.appendingPathComponent("settings.sqlite3").path)
    }
}

import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderTestSupport
@testable import MyCoderStorage

@Suite("Exact command disabled metadata owner and schema")
struct CommandDisabledSQLiteStoreTests {
    @Test("Exact BLOB keys, independent per-key updates and schema metadata are real SQLite behavior")
    func exactKeysAndPerNameUpdates() throws {
        try #require(TestRunDetector.isRunningTests)
        let manager = DatabaseManager.createInMemory()
        let generation = try #require(manager.startupReadReceipt)
        let a = "e\u{0301}"
        let b = "é"
        #expect(try manager.commandDisabledNames(expectedGeneration: generation).isEmpty)
        #expect(try manager.changeCommandDisabled(name: a, disabled: true, expectedGeneration: generation))
        #expect(try manager.changeCommandDisabled(name: b, disabled: true, expectedGeneration: generation))
        #expect(try manager.commandDisabledNames(expectedGeneration: generation).map { Data($0.utf8) }
                 == [Data(a.utf8), Data(b.utf8)])
        #expect(try !manager.changeCommandDisabled(name: a, disabled: nil, expectedGeneration: generation))
        #expect(try manager.commandDisabledNames(expectedGeneration: generation).map { Data($0.utf8) }
                 == [Data(b.utf8)])
        #expect(try !manager.changeCommandDisabled(name: a, disabled: false, expectedGeneration: generation))
        let sql = try #require(manager.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
    }

    @Test("A missing table or injected temporary trigger never gains read/write authority",
          arguments: [false, true])
    func malformedOrMissingSchemaFailsClosed(trigger: Bool) throws {
        try #require(TestRunDetector.isRunningTests)
        let manager = DatabaseManager.createInMemory()
        let generation = try #require(manager.startupReadReceipt)
        let sql = try #require(manager.db)
        if trigger {
            try sql.execute("""
                CREATE TEMP TRIGGER injected_command_trigger AFTER INSERT ON main.command_disabled_names_v1
                BEGIN SELECT RAISE(ABORT,'not an owned command write'); END
                """)
        } else {
            try sql.execute("DROP TABLE main.command_disabled_names_v1")
        }
        #expect(throws: CommandDisabledSQLiteStore.Failure.incompatibleSchema) {
            try manager.commandDisabledNames(expectedGeneration: generation)
        }
        #expect(throws: CommandDisabledSQLiteStore.Failure.incompatibleSchema) {
            try manager.changeCommandDisabled(name: "refused", disabled: true, expectedGeneration: generation)
        }
        if trigger {
            try sql.execute("DROP TRIGGER temp.injected_command_trigger")
            #expect(try manager.commandDisabledNames(expectedGeneration: generation).isEmpty)
        } else {
            #expect(throws: CommandDisabledSQLiteStore.Failure.incompatibleSchema) {
                try CommandDisabledSQLiteStore.prepare(on: sql)
            }
            #expect(try sql.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name='command_disabled_names_v1'") as? Int64 == 0)
            #expect(try sql.scalar("SELECT edition FROM main.command_disabled_settings_owner_v1") as? Int64 == 1)
        }
    }

    @Test("An existing settings table with missing owner marker is never adopted")
    func missingMarkerCannotBeHealed() throws {
        try #require(TestRunDetector.isRunningTests)
        let manager = DatabaseManager.createInMemory()
        let generation = try #require(manager.startupReadReceipt)
        let sql = try #require(manager.db)
        #expect(try manager.changeCommandDisabled(name: "retained", disabled: true, expectedGeneration: generation))
        try sql.execute("DROP TABLE main.command_disabled_settings_owner_v1")
        #expect(throws: CommandDisabledSQLiteStore.Failure.incompatibleSchema) {
            try CommandDisabledSQLiteStore.prepare(on: sql)
        }
        #expect(throws: CommandDisabledSQLiteStore.Failure.incompatibleSchema) {
            try manager.commandDisabledNames(expectedGeneration: generation)
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM main.command_disabled_names_v1") as? Int64 == 1)
        #expect(try sql.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name='command_disabled_settings_owner_v1'") as? Int64 == 0)
    }
    @Test("A normal reopen retains the application DB but never repairs a partially missing command settings namespace",
          arguments: [false, true])
    func actualReopenNeverRepairsMissingHalf(markerMissing: Bool) throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let url = try fixture.fileURL(named: "command-settings.sqlite")
            let manager = DatabaseManager(preparingAt: url)
            let generation = try #require(manager.startupReadReceipt)
            #expect(try manager.changeCommandDisabled(name: "retained", disabled: true, expectedGeneration: generation))
            let table = markerMissing ? "command_disabled_settings_owner_v1" : "command_disabled_names_v1"
            do {
                let sql = try #require(manager.db)
                try sql.execute("DROP TABLE main.\(table)")
            }
            manager.disconnectForReset()
            let reopened = DatabaseManager(preparingAt: url)
            defer { reopened.disconnectForReset() }
            let next = try #require(reopened.startupReadReceipt)
            #expect(next != generation)
            #expect(throws: CommandDisabledSQLiteStore.Failure.incompatibleSchema) {
                try reopened.commandDisabledNames(expectedGeneration: next)
            }
            #expect(throws: CommandDisabledSQLiteStore.Failure.incompatibleSchema) {
                try reopened.changeCommandDisabled(name: "refused", disabled: true, expectedGeneration: next)
            }
            let sql = try #require(reopened.db)
            #expect(try sql.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name=?", table) as? Int64 == 0)
            if markerMissing {
                #expect(try sql.scalar("SELECT COUNT(*) FROM main.command_disabled_names_v1") as? Int64 == 1)
            } else {
                #expect(try sql.scalar("SELECT edition FROM main.command_disabled_settings_owner_v1") as? Int64 == 1)
            }
        }
    }

    @Test("An installed namespace can be prepared while another physical connection holds the writer lock",
          arguments: ["delete", "wal"])
    func installedPreparationDoesNotRequestWriterLock(journal: String) throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let url = try fixture.fileURL(named: "command-settings.sqlite")
            let manager = DatabaseManager(preparingAt: url)
            defer { manager.disconnectForReset() }
            let generation = try #require(manager.startupReadReceipt)
            let sql = try #require(manager.db)
            try #require(journal == "delete" || journal == "wal")
            let installedMode = try sql.scalar("PRAGMA journal_mode=\(journal)") as? String
            try #require(installedMode == journal)
            sql.busyTimeout = 0
            let writer = try Connection(url.path)
            writer.busyTimeout = 0
            #expect(try sql.scalar("PRAGMA busy_timeout") as? Int64 == 0)
            #expect(try manager.changeCommandDisabled(name: "initial", disabled: true, expectedGeneration: generation))
            try writer.transaction(.immediate) {
                try writer.run("INSERT INTO main.command_disabled_names_v1(name) VALUES (?)",
                    Blob(bytes: Array("pending".utf8)))
                // Positive lock control: an immediate reservation fails with
                // SQLITE_BUSY on the exact same reader before preparation.
                try requireBusyWriterRefusal { try sql.transaction(.immediate) { } }
                try CommandDisabledSQLiteStore.prepare(on: sql)
                #expect(try manager.commandDisabledNames(expectedGeneration: generation) == ["initial"])
            }
            #expect(try manager.commandDisabledNames(expectedGeneration: generation) == ["initial", "pending"])
            #expect(manager.startupReadReceipt == generation)
            #expect(try sql.scalar("PRAGMA busy_timeout") as? Int64 == 0)
        }
    }

    @Test("A genuinely absent namespace still requires a writer reservation before first installation")
    func firstInstallRequiresWriterAndCanRetry() throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let url = try fixture.fileURL(named: "first-install.sqlite")
            let sql = try Connection(url.path)
            sql.busyTimeout = 0
            try sql.execute("CREATE TABLE unrelated_fixture (id INTEGER PRIMARY KEY)")
            let writer = try Connection(url.path)
            writer.busyTimeout = 0
            try writer.transaction(.immediate) {
                try writer.run("INSERT INTO unrelated_fixture(id) VALUES (1)")
                try requireBusyWriterRefusal { try CommandDisabledSQLiteStore.prepare(on: sql) }
                #expect(try sql.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'command_disabled_*'") as? Int64 == 0)
                #expect(try sql.scalar("SELECT COUNT(*) FROM unrelated_fixture") as? Int64 == 0)
            }
            #expect(try sql.scalar("SELECT COUNT(*) FROM unrelated_fixture") as? Int64 == 1)
            try CommandDisabledSQLiteStore.prepare(on: sql)
            #expect(try CommandDisabledSQLiteStore.names(on: sql).isEmpty)
            #expect(try sql.scalar("SELECT edition FROM main.command_disabled_settings_owner_v1 WHERE id=1") as? Int64 == 1)
            #expect(try sql.scalar("SELECT COUNT(*) FROM unrelated_fixture") as? Int64 == 1)
        }
    }

    @Test("The committed destination deny gate remains visible to another connection while its writer is refused",
          arguments: [false, true])
    func renameGateBlocksIndependentWriter(sourceDisabled: Bool) throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let url = try fixture.fileURL(named: "rename-settings.sqlite")
            let manager = DatabaseManager(preparingAt: url)
            defer { manager.disconnectForReset() }
            let generation = try #require(manager.startupReadReceipt)
            let peer = try Connection(url.path)
            peer.busyTimeout = 0
            let destination = Blob(bytes: Array("destination".utf8))
            _ = try manager.changeCommandDisabled(name: "source", disabled: sourceDisabled, expectedGeneration: generation)
            try manager.performOwnedCommandFileUpdate(from: "source", to: "destination", expectedGeneration: generation) {
                #expect(try peer.scalar("SELECT 1 FROM main.command_disabled_names_v1 WHERE name=?", destination) as? Int64 == 1)
                try requireBusyWriterRefusal { _ = try peer.run("DELETE FROM main.command_disabled_names_v1 WHERE name=?", destination) }
            }
            let names = try manager.commandDisabledNames(expectedGeneration: generation)
            #expect(names == (sourceDisabled ? ["destination"] : []))
        }
    }

    private func requireBusyWriterRefusal(_ operation: () throws -> Void) throws {
        do {
            try operation()
            Issue.record("Expected the independent physical writer to deny reservation")
        } catch {
            let sqlite = try #require(error as? SQLite.Result)
            // SQLITE_BUSY is the primary code 5; extended codes retain it in the low byte.
            switch sqlite {
            case .error(_, let code, _): #expect(code == 5)
            case .extendedError(_, let code, _): #expect(code & 0xff == 5)
            }
        }
    }

}

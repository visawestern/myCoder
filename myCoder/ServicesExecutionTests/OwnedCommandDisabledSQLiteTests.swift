import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

@MainActor
@Suite("Command disabled settings in the owned application database", .serialized)
struct OwnedCommandDisabledSQLiteTests {
    @Test("Same physical database sees both per-command updates and persists through reopen, foreign owner stays empty")
    func exactSharedDatabaseAndReopen() throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let url = try fixture.fileURL(named: "fixture.db")
            let firstDB = DatabaseManager(preparingAt: url)
            defer { firstDB.disconnectForReset() }
            let first = OwnedCommandDisabledStateStore(database: firstDB)
            let second = OwnedCommandDisabledStateStore(database: firstDB)
            let foreignDB = DatabaseManager.createInMemory()
            let foreign = OwnedCommandDisabledStateStore(database: foreignDB)
            try #require(try first.disabledCommandNames().isEmpty && foreign.disabledCommandNames().isEmpty)
            try CommandFileManager.setEnabled("alpha", enabled: false, state: first)
            try CommandFileManager.setEnabled("beta", enabled: false, state: second)
            #expect(try first.disabledCommandNames() == ["alpha", "beta"])
            #expect(try second.disabledCommandNames() == ["alpha", "beta"])
            #expect(try foreign.disabledCommandNames().isEmpty)
            #expect(try CommandFileManager.toggleEnabled(name: "alpha", state: second))
            #expect(try first.disabledCommandNames() == ["beta"])
            firstDB.disconnectForReset()
            #expect(CommandFileManager.isDisabled("alpha", state: first))
            #expect(throws: (any Error).self) {
                try CommandFileManager.setEnabled("beta", enabled: true, state: first)
            }
            let reopenedDB = DatabaseManager(preparingAt: url)
            defer { reopenedDB.disconnectForReset() }
            let reopened = OwnedCommandDisabledStateStore(database: reopenedDB)
            #expect(try reopened.disabledCommandNames() == ["beta"])
            #expect(!CommandFileManager.isDisabled("alpha", state: reopened))
            #expect(CommandFileManager.isDisabled("beta", state: reopened))
        }
    }

    private enum RenameFixtureFailure: Error { case rewrite }

    private final class RefuseRewrite: FileManager, @unchecked Sendable {
        let old: URL
        let new: URL
        private(set) var sawMovedOriginal = false
        init(old: URL, new: URL) { self.old = old; self.new = new; super.init() }
        override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                      attributes: [FileAttributeKey: Any]? = nil) throws {
            sawMovedOriginal = !fileExists(atPath: old.path) && fileExists(atPath: new.path)
            throw RenameFixtureFailure.rewrite
        }
    }

    @Test("A failed actual rename rewrite restores the original inode and bytes; no destination is enabled",
          arguments: [false, true])
    func failedRewriteRollsBackExactFile(sourceDisabled: Bool) throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            let database = DatabaseManager.createInMemory()
            let state = OwnedCommandDisabledStateStore(database: database)
            try CommandFileManager.create(name: "old", description: "old", template: "old source", homeDirectory: home)
            try CommandFileManager.setEnabled("old", enabled: !sourceDisabled, state: state)
            let oldURL = CommandFileManager.fileURL(name: "old", homeDirectory: home)
            let newURL = CommandFileManager.fileURL(name: "new", homeDirectory: home)
            let original = try Data(contentsOf: oldURL)
            let identity = try #require(OwnedCommandFileIdentity.capture(oldURL))
            let manager = RefuseRewrite(old: oldURL, new: newURL)
            #expect(throws: RenameFixtureFailure.self) {
                try CommandFileManager.update(from: "old", name: "new", description: "new", template: "replacement",
                    homeDirectory: home, fileManager: manager, state: state)
            }
            #expect(manager.sawMovedOriginal)
            #expect(OwnedCommandFileIdentity.capture(oldURL) == identity)
            #expect(try Data(contentsOf: oldURL) == original)
            #expect(OwnedCommandFileIdentity.absent(newURL))
            #expect(CommandFileManager.isDisabled("old", state: state) == sourceDisabled)
            #expect(CommandFileManager.isDisabled("new", state: state))
        }
    }

    @Test("Renaming an enabled command into a previously disabled destination preserves the destination's deny state across reopen")
    func enabledRenameRetainsExistingDestinationDeny() throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            let url = try fixture.fileURL(named: "rename-fixture.sqlite")
            let db = DatabaseManager(preparingAt: url)
            defer { db.disconnectForReset() }
            let state = OwnedCommandDisabledStateStore(database: db)
            let from = "source", to = "destination"
            let original = CommandFileManager.fileURL(name: from, homeDirectory: home)
            let target = CommandFileManager.fileURL(name: to, homeDirectory: home)
            try CommandFileManager.create(name: from, description: "original metadata", template: "original body", homeDirectory: home)
            try CommandFileManager.setEnabled(to, enabled: false, state: state)
            try CommandFileManager.setEnabled("unrelated", enabled: false, state: state)
            let before = try CommandFileManager.load(homeDirectory: home, state: state)
            try #require(before.count == 1)
            try #require(before[0].name == from && before[0].isEnabled)
            try #require(OwnedCommandFileIdentity.absent(target))
            try #require(try state.disabledCommandNames() == ["destination", "unrelated"])

            try CommandFileManager.update(from: from, name: to, description: "renamed metadata", template: "new body",
                homeDirectory: home, state: state)
            #expect(OwnedCommandFileIdentity.absent(original))
            #expect(try Data(contentsOf: target) == Data(CommandFileManager.render(name: to,
                description: "renamed metadata", template: "new body").utf8))
            let after = try CommandFileManager.load(homeDirectory: home, state: state)
            try #require(after.count == 1)
            #expect(after[0].name == to)
            #expect(!after[0].isEnabled && after[0].path == target.path)
            #expect(try state.disabledCommandNames() == ["destination", "unrelated"])
            db.disconnectForReset()
            let reopenedDB = DatabaseManager(preparingAt: url)
            defer { reopenedDB.disconnectForReset() }
            let reopened = OwnedCommandDisabledStateStore(database: reopenedDB)
            let reopenedRows = try CommandFileManager.load(homeDirectory: home, state: reopened)
            try #require(reopenedRows.count == 1)
            #expect(reopenedRows[0].name == to && !reopenedRows[0].isEnabled)
            #expect(try reopened.disabledCommandNames() == ["destination", "unrelated"])
        }
    }

    @Test("Editing the same disabled physical filename changes only its requested template/metadata and keeps its deny state")
    func sameNameDisabledEditKeepsDeny() throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            let url = try fixture.fileURL(named: "edit-fixture.sqlite")
            let db = DatabaseManager(preparingAt: url)
            defer { db.disconnectForReset() }
            let state = OwnedCommandDisabledStateStore(database: db)
            let name = "same"
            let target = CommandFileManager.fileURL(name: name, homeDirectory: home)
            try CommandFileManager.create(name: name, description: "before", template: "before body", homeDirectory: home)
            try CommandFileManager.setEnabled(name, enabled: false, state: state)
            try CommandFileManager.setEnabled("unrelated", enabled: false, state: state)
            let original = try Data(contentsOf: target)
            let before = try CommandFileManager.load(homeDirectory: home, state: state)
            try #require(before.count == 1)
            try #require(before[0].name == name && !before[0].isEnabled)
            let namesBefore = try state.disabledCommandNames()
            try #require(namesBefore == ["same", "unrelated"])

            try CommandFileManager.update(from: name, name: name, description: "after", template: "after body {{input}}",
                homeDirectory: home, state: state)
            let edited = try Data(contentsOf: target)
            #expect(edited != original)
            #expect(edited == Data(CommandFileManager.render(name: name, description: "after", template: "after body {{input}}").utf8))
            #expect(CommandFileManager.templateBody(named: name, argument: "fixture", homeDirectory: home) == "after body fixture")
            let after = try CommandFileManager.load(homeDirectory: home, state: state)
            try #require(after.count == 1)
            #expect(after[0].name == name)
            #expect(after[0].description == "after" && after[0].path == target.path && !after[0].isEnabled)
            #expect(try state.disabledCommandNames() == namesBefore)
            db.disconnectForReset()
            let reopenedDB = DatabaseManager(preparingAt: url)
            defer { reopenedDB.disconnectForReset() }
            let reopened = OwnedCommandDisabledStateStore(database: reopenedDB)
            #expect(try reopened.disabledCommandNames() == namesBefore)
            let reopenedRows = try CommandFileManager.load(homeDirectory: home, state: reopened)
            try #require(reopenedRows.count == 1)
            #expect(reopenedRows[0].name == name && !reopenedRows[0].isEnabled)
            #expect(try Data(contentsOf: target) == edited)
        }
    }

    @Test("Retired owner cannot rename a real command or alter the fresh database")
    func retiredRenameLeavesFilesUntouched() throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            let db = DatabaseManager.createInMemory()
            let state = OwnedCommandDisabledStateStore(database: db)
            try CommandFileManager.create(name: "old", description: "", template: "unchanged", homeDirectory: home)
            try CommandFileManager.setEnabled("old", enabled: false, state: state)
            let oldURL = CommandFileManager.fileURL(name: "old", homeDirectory: home)
            let newURL = CommandFileManager.fileURL(name: "new", homeDirectory: home)
            let original = try Data(contentsOf: oldURL)
            try db.reset()
            #expect(throws: (any Error).self) {
                try CommandFileManager.update(from: "old", name: "new", description: "", template: "refused", homeDirectory: home, state: state)
            }
            #expect(try Data(contentsOf: oldURL) == original)
            #expect(OwnedCommandFileIdentity.absent(newURL))
            #expect(try OwnedCommandDisabledStateStore(database: db).disabledCommandNames().isEmpty)
        }
    }

    @Test("Full database reset makes a new default state; old adapter refuses and does not alter it")
    func resetRetiresCapturedAdapter() throws {
        try #require(TestRunDetector.isRunningTests)
        let db = DatabaseManager.createInMemory()
        let original = OwnedCommandDisabledStateStore(database: db)
        try CommandFileManager.setEnabled("disabled", enabled: false, state: original)
        #expect(CommandFileManager.isDisabled("disabled", state: original))
        try db.reset()
        #expect(CommandFileManager.isDisabled("unavailable-is-not-enabled", state: original))
        #expect(throws: (any Error).self) {
            try CommandFileManager.setEnabled("foreign-reset", enabled: false, state: original)
        }
        let current = OwnedCommandDisabledStateStore(database: db)
        #expect(try current.disabledCommandNames().isEmpty)
        #expect(!CommandFileManager.isDisabled("disabled", state: current))
        try CommandFileManager.setEnabled("current", enabled: false, state: current)
        #expect(try current.disabledCommandNames() == ["current"])
    }
}

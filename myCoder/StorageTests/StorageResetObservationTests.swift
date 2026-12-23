import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Storage reset reports only observed incomplete work")
struct StorageResetObservationTests {
    private let fixtureHome = URL(fileURLWithPath: "/synthetic-reset-observation", isDirectory: true)
    private var mainPath: String { MyCoderPaths.globalDatabaseURL(homeDirectory: fixtureHome).path }

    @Test func observesTheExistingFullResetActionsOnceAndInOrder() {
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: fixtureHome)
        var effects: [String] = []
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath) {
            effects.append($0)
        } reopen: {
            effects.append("reopen")
        }
        let expected = plan.deletesPaths.flatMap { target in
            [target, target + "-journal", target + "-wal", target + "-shm"]
        }
        #expect(effects == expected + ["reopen"])
        #expect(!result.isIncomplete)
    }

    @Test("Cache scope cannot route to file removal or reopen, even with an invalid plan")
    func cacheScopeIgnoresUnsafeFilesystemPlan() {
        let plan = StorageResetPlan(scope: .appCacheOnly, deletesPaths: [mainPath])
        var effects: [String] = []
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath) {
            effects.append($0)
        } reopen: {
            effects.append("reopen")
        }
        #expect(effects.isEmpty)
        #expect(!result.isIncomplete)
    }

    @Test("Absent legacy files and sidecars are not failures")
    func ignoresOnlyRecognizedFileNotFound() {
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: fixtureHome)
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath) { path in
            if path.hasSuffix("-wal") { throw POSIXError(.ENOENT) }
            if path.hasSuffix("-shm") { throw CocoaError(.fileReadNoSuchFile) }
            throw CocoaError(.fileNoSuchFile)
        } reopen: {}
        #expect(!result.isIncomplete)
    }

    @Test("Denied removal on a non-retried legacy target stays visible after reopen")
    func showsLegacyFailureWithoutDisclosure() {
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: fixtureHome)
        let blocked = MyCoderPaths.registryURL(homeDirectory: fixtureHome).path
        var effects: [String] = []
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath) { target in
            effects.append(target)
            if target == blocked { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: blocked]) }
        } reopen: {
            effects.append("reopen")
        }
        #expect(effects.filter { $0 == blocked }.count == 1)
        #expect(effects.last == "reopen")
        #expect(result.isIncomplete && result.legacyRemovalFailed && !result.reopenFailed)
        #expect(!String(describing: result).contains(blocked))
    }

    @Test("A cache-only reset does not hide the last known full-reset legacy failure")
    func persistenceAcrossDifferentScopes() {
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: fixtureHome)
        let legacyFailure = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath) { _ in
            throw POSIXError(.EACCES)
        } reopen: {}
        #expect(legacyFailure.legacyRemovalFailed)
        let noObservedFailure = StorageResetObservation()
        let failedCache = legacyFailure.recordingCacheClearFailure(true)
        #expect(failedCache.cacheClearFailed && failedCache.isIncomplete)
        let clearedCache = failedCache.recordingCacheClearFailure(false)
        #expect(clearedCache.legacyRemovalFailed && clearedCache.databaseRemovalFailed)
        #expect(!clearedCache.cacheClearFailed && clearedCache.isIncomplete)
        #expect(StorageResetObservation().recordingCacheClearFailure(true).isIncomplete)
        #expect(!legacyFailure.applying(noObservedFailure, for: .fullDatabase).isIncomplete)
    }

    @Test("Only matching retry evidence clears the corresponding canonical removal failure")
    func legacyProjectTargetIsNotConfusedWithRetriedDatabase() {
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: fixtureHome)
        let legacyFolder = MyCoderPaths.appDir(homeDirectory: fixtureHome).appendingPathComponent("projects").path
        let retried = StorageResetLogic.executeObservingFailures(
            plan, databasePath: mainPath, retryDatabasePath: mainPath
        ) { path in
            if path == mainPath + "-wal" { throw POSIXError(.EACCES) }
        } reopen: { retries in
            retries.recordRemoved(.wal)
        }
        #expect(!retried.isIncomplete)
        let legacy = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath) { path in
            if path == legacyFolder + "-wal" {
                throw NSError(domain: "fixture.other-domain", code: NSFileNoSuchFileError)
            }
        } reopen: {}
        #expect(legacy.legacyRemovalFailed)
    }

    @Test("SQLite read-only and locked failures each surface from the existing reopen callback")
    func reportsActualSQLiteFailures() throws {
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: fixtureHome)
        let readonly = try Connection(.inMemory)
        try readonly.execute("PRAGMA query_only=ON")
        let readonlyFailure = try observeSQLiteFailure(plan, db: readonly, expected: "readonly")
        #expect(readonlyFailure.reopenFailed && !readonlyFailure.legacyRemovalFailed)

        let uri = "file:storage-reset-observation-" + UUID().uuidString + "?mode=memory&cache=shared"
        let holder = try Connection(.uri(uri))
        let contender = try Connection(.uri(uri))
        contender.busyTimeout = 0
        try holder.execute("CREATE TABLE lock_fixture(id INTEGER)")
        try holder.run("BEGIN IMMEDIATE")
        let lockedFailure = try observeSQLiteFailure(plan, db: contender, expected: "locked")
        try holder.run("ROLLBACK")
        #expect(lockedFailure.reopenFailed && !lockedFailure.legacyRemovalFailed)
        #expect(try contender.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name = 'reopen_fixture'") as? Int64 == 0)
        let usable = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath, remove: { _ in }) {
            try contender.execute("CREATE TABLE reopen_fixture(id INTEGER)")
        }
        #expect(!usable.isIncomplete)
    }

    @Test("Not-found while reopening still means the database could not be opened")
    func missingReopenIsNotTreatedAsAnAbsentOptionalFile() {
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: fixtureHome)
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath, remove: { _ in }) {
            throw CocoaError(.fileNoSuchFile)
        }
        #expect(result.isIncomplete && result.reopenFailed)
    }

    private func observeSQLiteFailure(_ plan: StorageResetPlan, db: Connection, expected: String) throws -> StorageResetObservation {
        var sqliteFailure: SQLite.Result?
        let observation = StorageResetLogic.executeObservingFailures(plan, databasePath: mainPath, remove: { _ in }) {
            do {
                try db.execute("CREATE TABLE reopen_fixture(id INTEGER)")
            } catch let failure as SQLite.Result {
                sqliteFailure = failure
                throw failure
            }
        }
        let failure = try #require(sqliteFailure)
        #expect(String(describing: failure).contains(expected))
        return observation
    }
}

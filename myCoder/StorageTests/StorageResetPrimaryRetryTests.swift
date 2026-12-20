import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Primary database reset reports unresolved retry failures")
struct StorageResetPrimaryRetryTests {
    private let home = URL(fileURLWithPath: "/synthetic-primary-retry", isDirectory: true)
    private var path: String { MyCoderPaths.globalDatabaseURL(homeDirectory: home).path }
    private var plan: StorageResetPlan { StorageResetLogic.plan(for: .appCacheOnly, homeDirectory: home) }

    @Test(arguments: ["removed", "cocoa-not-found", "posix-not-found"])
    func confirmedMatchingRetryClearsInitialFailure(action: String) {
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: path, retryDatabasePath: path) { target in
            if target == path { throw POSIXError(.EACCES) }
        } reopen: { retries in
            switch action {
            case "cocoa-not-found":
                retries.recordFailure(.database, error: CocoaError(.fileNoSuchFile))
            case "posix-not-found":
                retries.recordFailure(.database, error: POSIXError(.ENOENT))
            default:
                retries.recordRemoved(.database)
            }
        }
        #expect(!result.isIncomplete)
    }

    @Test("Double denial remains visible when the surviving old database opens")
    func failedPrimaryAndWALRemovalsRemainIncompleteAfterOldDataReopens() throws {
        let uri = "file:synthetic-primary-retry-" + UUID().uuidString + "?mode=memory&cache=shared"
        let old = try Connection(.uri(uri))
        try old.execute("CREATE TABLE history (item TEXT); INSERT INTO history VALUES ('old fixture row')")
        let denied = CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: path])
        var reopenedRow: String?
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: path, retryDatabasePath: path) { target in
            if target == path || target == path + "-wal" { throw denied }
        } reopen: { retries in
            retries.recordFailure(.database, error: denied)
            retries.recordFailure(.wal, error: denied)
            let survivingDatabase = try Connection(.uri(uri))
            reopenedRow = try survivingDatabase.scalar("SELECT item FROM history") as? String
        }
        #expect(reopenedRow == "old fixture row")
        #expect(result.databaseRemovalFailed && !result.reopenFailed && !result.legacyRemovalFailed)
        #expect(result.isIncomplete)
        #expect(!String(describing: result).contains(path))
    }

    @Test("Different database, missing retry, or different member cannot clear a known failure")
    func rejectsUnrelatedOrMissingResolution() {
        let denied = POSIXError(.EPERM)
        let skip = StorageResetLogic.executeObservingFailures(plan, databasePath: path, retryDatabasePath: path) { target in
            if target == path + "-wal" { throw denied }
        } reopen: { _ in /* existence gate supplied no outcome */ }
        #expect(skip.databaseRemovalFailed)
        let wrongPath = StorageResetLogic.executeObservingFailures(
            plan, databasePath: path, retryDatabasePath: path + "-unrelated"
        ) { target in
            if target == path { throw denied }
        } reopen: { retries in
            retries.recordRemoved(.database)
        }
        #expect(wrongPath.databaseRemovalFailed)
        let wrongPart = StorageResetLogic.executeObservingFailures(plan, databasePath: path, retryDatabasePath: path) { target in
            if target == path + "-wal" { throw denied }
        } reopen: { retries in
            retries.recordRemoved(.database)
        }
        #expect(wrongPart.databaseRemovalFailed)
    }

    @Test("A thrown reopen preserves the recorded failed retry")
    func retryEvidenceSurvivesRealInMemorySQLiteError() throws {
        let db = try Connection(.inMemory)
        try db.execute("PRAGMA query_only=ON")
        var sqliteError: SQLite.Result?
        let result = StorageResetLogic.executeObservingFailures(plan, databasePath: path, retryDatabasePath: path) { _ in
            // Initial pass saw no failure. A retry can still fail if a file
            // is now present; that failure cannot be lost at the boundary.
        } reopen: { retries in
            retries.recordFailure(.rollbackJournal, error: POSIXError(.EACCES))
            do {
                try db.execute("CREATE TABLE synthetic_failed_reopen(id INTEGER)")
            } catch let error as SQLite.Result {
                sqliteError = error
                throw error
            }
        }
        #expect(String(describing: try #require(sqliteError)).contains("readonly"))
        #expect(result.reopenFailed && result.databaseRemovalFailed && result.isIncomplete)
    }
}

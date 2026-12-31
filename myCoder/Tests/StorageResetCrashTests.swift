import Foundation
import XCTest
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import myCoder

@MainActor
final class StorageResetCrashTests: XCTestCase {

    // Round 10 real claim: the crash happens when resetStorage() is called
    // while the navigation index is out of bounds (didSet during reset).
    // The current implementation does not reproduce the crash, but these
    // tests pin the invariant that nuclear-state clearing must keep the
    // navigation stack consistent.
    //
    // Round 14 (test-safety): these tests used to call
    // `resetStorage(scope: .appCacheOnly)` with default args, which deleted
    // the REAL user's ~/.mycoder/mycoder.db and dropped every table via
    // `DatabaseManager.shared.reset()`. They now run in a temp sandbox with a
    // no-op database reset, so running the test suite can never destroy real
    // user data (devil's-advocate re-audit 2026-08-01).

    /// A temp home + no-op DB reset so the test exercises the SAME code path
    /// (plan computation, deletion loop, in-memory clearing) without touching
    /// the real home directory or the real singleton database.
    private func makeSandbox() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reset-crash-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeState(sandbox: URL, database: DatabaseManager = .createInMemory()) -> AppState {
        AppState(defaults: TestDefaults("storage-reset"),
                 databaseBridge: DatabaseBridge(db: database, projectHomeDirectory: sandbox))
    }

    private func sandboxedReset(_ appState: AppState, sandbox: URL) {
        appState.resetStorage(
            scope: .fullDatabase,
            homeDirectory: sandbox,
            resetDatabase: { /* no-op: never touch the real DatabaseManager.shared */ }
        )
    }

    func testNavigationIndexBoundsAfterResetStorage() throws {
        let sandbox = makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let appState = makeState(sandbox: sandbox)
        let ws1 = Workspace(id: "w1", name: "One", path: "/tmp/one", tasks: [])
        let ws2 = Workspace(id: "w2", name: "Two", path: "/tmp/two", tasks: [])
        // Simulate browsing back/forward.
        appState.selectedWorkspace = ws1
        appState.selectedWorkspace = ws2
        appState.navigateBack()
        appState.navigateForward()
        // Now reset — the didSet will mutate navigationHistory.
        sandboxedReset(appState, sandbox: sandbox)
        XCTAssertNil(appState.selectedWorkspace)
        XCTAssertNil(appState.selectedSession)
        XCTAssertTrue(appState.navigationHistory.isEmpty)
        XCTAssertEqual(appState.navigationIndex, -1)
    }

    func testResetStorageMultipleTimes() throws {
        let sandbox = makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let appState = makeState(sandbox: sandbox)
        appState.selectedWorkspace = Workspace(id: "w1", name: "A", path: "/tmp/a", tasks: [])
        // Call twice — second call must not crash.
        sandboxedReset(appState, sandbox: sandbox)
        sandboxedReset(appState, sandbox: sandbox)
        XCTAssertTrue(appState.navigationHistory.isEmpty)
        XCTAssertEqual(appState.navigationIndex, -1)
    }

    func testCacheClearKeepsDatabaseFilesChatsSettingsAndSelectionEvenOnFailure() throws {
        let sandbox = makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let db = DatabaseManager.createInMemory()
        let appState = makeState(sandbox: sandbox, database: db)
        let workspace = Workspace(id: "w1", name: "One", path: sandbox.path, tasks: [])
        appState.selectedWorkspace = workspace
        try db.insertProject(id: workspace.id, name: "One", path: sandbox.path)
        try db.insertSession(id: "fixture-chat", projectId: workspace.id, title: "Keep", directory: sandbox.path)
        _ = try db.loadOrInitializeInterfaceLayout()
        let layout = try db.updateInterfaceLayout(.sidebar, width: 315)
        // Passive metadata is part of the shared application database, not a cache.
        let remoteProjectPath = sandbox.appendingPathComponent("remote-project").path
        try db.insertProject(id: remoteProjectPath, name: "Remote fixture", path: remoteProjectPath,
                             stableId: "remote-cache-fixture")
        let project = try XCTUnwrap(ProjectRemoteTarget.Project(stableID: "remote-cache-fixture",
                                                               registeredRoot: remoteProjectPath))
        let generation = try XCTUnwrap(db.startupReadReceipt)
        let visit = try XCTUnwrap(db.captureProjectRemoteTargetRegistry(project: project, expectedGeneration: generation))
        let endpoint = try XCTUnwrap(ProjectRemoteTarget.Endpoint(host: "synthetic.example", login: "fixture", port: 22))
        let record = try db.createProjectRemoteTarget(visit: visit, endpoint: endpoint, remoteRoot: "/fixture",
                                                       hostKeySHA256: Data(repeating: 2, count: 32))
        let base = MyCoderPaths.globalDatabaseURL(homeDirectory: sandbox)
        try FileManager.default.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
        let markers = try StorageResetDatabaseMember.allCases.map { member in
            let url = URL(fileURLWithPath: base.path + member.rawValue)
            let contents = Data(("fixture" + member.rawValue).utf8)
            try contents.write(to: url)
            return (url, contents)
        }
        var cacheCalls = 0
        var reopenCalls = 0
        for shouldFail in [true, false] {
            AppLog.$failureSink.withValue({ _ in }) {
                appState.resetStorage(
                    scope: .appCacheOnly, homeDirectory: sandbox, resetDatabase: { reopenCalls += 1 },
                    clearCache: {
                        cacheCalls += 1
                        if shouldFail { throw CocoaError(.fileWriteNoPermission) }
                    }
                )
            }
            XCTAssertEqual(appState.presentation.storageResetObservation.isIncomplete, shouldFail)
            XCTAssertEqual(appState.selectedWorkspace?.id, workspace.id)
            XCTAssertTrue(try db.hasSession(id: "fixture-chat"))
            XCTAssertEqual(try db.readInterfaceLayoutIfPresent(), layout)
            XCTAssertEqual(try db.readProjectRemoteTarget(id: record.target.id, visit: visit), record)
            for (url, contents) in markers {
                XCTAssertEqual(try Data(contentsOf: url), contents)
            }
        }
        XCTAssertEqual(cacheCalls, 2)
        XCTAssertEqual(reopenCalls, 0)
    }
}

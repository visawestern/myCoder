import Foundation
import Testing
import Synchronization
import class SQLite.Connection
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Synthetic SQL trace counts only; no statements or private data are retained.
private final class PendingJournalSQLTrace: Sendable {
    private struct Counts {
        var all = 0
        var boundedReads = 0
    }
    private let counts = Mutex(Counts())
    private let table: String

    init(table: String) { self.table = table }

    func note(_ statement: String) {
        counts.withLock {
            $0.all += 1
            if statement.contains("FROM \"\(table)\"") && statement.contains("LIMIT 51") {
                $0.boundedReads += 1
            }
        }
    }

    var all: Int { counts.withLock { $0.all } }
    var boundedReads: Int { counts.withLock { $0.boundedReads } }
}

/// Exercises the exact async helper used by the real file-journal control.
/// Actual private query-only SQLite, no native app, provider, network or file action.
@MainActor
@Suite("Admitted file-journal SQL dispatch", .serialized, .timeLimit(.minutes(1)))
struct PassiveRecordedFileJournalPendingReadTests {
    @Test("A cancelled, returned or superseded owner cannot dispatch SQL; current admitted owner reads exactly one bounded window")
    func staleQueuedReadDoesNotReachSQLite() async throws {
        let (fixture, first, other, sql, trace) = try makeFixture()
        sql.trace { trace.note($0) }
        defer { sql.trace(nil) }

        let stale = try fixture.admit()
        let queued = Task { @MainActor in
            await stale.readIfCurrent(bridge: fixture.bridge, current: { fixture.current() })
        }
        // No suspension before the two real selected-owner transitions.
        // Keep the old pending ID deliberately, so backend ABA alone must deny.
        fixture.select(other)
        fixture.select(first)
        let staleResult = await queued.value
        #expect(staleResult == nil && trace.all == 0)
        #expect(fixture.pendingRequestID == stale.authority.requestID)
        fixture.finish(stale)

        let cancelled = try fixture.admit()
        let cancelledTask = Task { @MainActor in
            await cancelled.readIfCurrent(bridge: fixture.bridge, current: { fixture.current() })
        }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        #expect(cancelledResult == nil && trace.all == 0)
        fixture.finish(cancelled)

        let superseded = try fixture.admit()
        let supersededTask = Task { @MainActor in
            await superseded.readIfCurrent(bridge: fixture.bridge, current: { fixture.current() })
        }
        // Same owner and prepared database, but a newer admitted request.
        fixture.finish(superseded)
        let current = try fixture.admit()
        let supersededResult = await supersededTask.value
        #expect(supersededResult == nil && trace.all == 0)
        #expect(fixture.pendingRequestID == current.authority.requestID)

        // Even the same underlying connection cannot make a different bridge
        // the carrier of the already admitted exact display request.
        let foreignBridge = DatabaseBridge(db: fixture.bridge.db,
            projectHomeDirectory: URL(fileURLWithPath: first.projectRoot))
        let foreign = await current.readIfCurrent(bridge: foreignBridge, current: { fixture.current() })
        #expect(foreign == nil && trace.all == 0)

        let result = await current.readIfCurrent(bridge: fixture.bridge, current: { fixture.current() })
        let snapshot = try #require(result)
        let (presented, pendingID) = fixture.current()
        #expect(current.accepts(snapshot, current: presented, pendingRequestID: pendingID))
        #expect(snapshot.scope == first && snapshot.rows.map(\.displayPath) == ["a.swift"])
        #expect(trace.all > 0 && trace.boundedReads == 1)

        // An actually completed read must still fail delivery after a new owner.
        fixture.select(other)
        let (changed, stillPending) = fixture.current()
        #expect(!current.accepts(snapshot, current: changed, pendingRequestID: stillPending))
        #expect(trace.boundedReads == 1)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private func makeFixture() throws -> (Fixture, PassiveRecordedFileJournalScope,
                                          PassiveRecordedFileJournalScope, Connection, PendingJournalSQLTrace) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:" && db.startupReadReceipt != nil)
        let sql = try #require(db.db)
        let root = "/synthetic/journal-dispatch"
        try db.insertProject(id: root, name: "Synthetic", path: root)
        let first = try #require(PassiveRecordedFileJournalScope(sessionID: "chat-e\u{0301}",
            projectRoot: root, workspaceRoot: root))
        let other = try #require(PassiveRecordedFileJournalScope(sessionID: "chat-\u{00e9}",
            projectRoot: root, workspaceRoot: root))
        try #require(first.sessionID == other.sessionID && first != other)
        try db.insertSession(id: first.sessionID, projectId: root, title: "A", directory: root)
        try db.insertSession(id: other.sessionID, projectId: root, title: "B", directory: root)
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        try sql.execute("""
            CREATE TABLE "\(table)" (
                id TEXT PRIMARY KEY, session_id TEXT NOT NULL, action_type TEXT NOT NULL,
                target_path TEXT, snapshot_id TEXT, metadata TEXT, created_at INTEGER NOT NULL,
                can_undo INTEGER NOT NULL
            )
            """)
        try sql.execute("""
            INSERT INTO "\(table)" VALUES
                ('record-a', '\(first.sessionID)', 'edit_file', '/synthetic/journal-dispatch/a.swift', NULL, NULL, 1, 1),
                ('record-b', '\(other.sessionID)', 'edit_file', '/synthetic/journal-dispatch/b.swift', NULL, NULL, 2, 1)
            """)
        try sql.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        return (Fixture(bridge: bridge, scope: first), first, other, sql, PendingJournalSQLTrace(table: table))
    }

    @MainActor
    private final class Fixture {
        let bridge: DatabaseBridge
        let sceneID = UUID()
        let selectionGeneration = UUID()
        var scope: PassiveRecordedFileJournalScope
        var backendVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        var readVisit = PassiveRecordedFileJournalReadVisit()
        var pendingRequestID: UUID?

        init(bridge: DatabaseBridge, scope: PassiveRecordedFileJournalScope) {
            self.bridge = bridge
            self.scope = scope
        }

        func current() -> (PassiveRecordedFileJournalReadReceipt?, UUID?) {
            (readVisit.receipt(sceneID: sceneID, selectionGeneration: selectionGeneration,
                backendVisit: backendVisit, scope: scope, generation: bridge.db.startupReadReceipt,
                bridgeIdentity: ObjectIdentifier(bridge)), pendingRequestID)
        }

        func admit() throws -> PassiveRecordedFileJournalPendingRead {
            let (receipt, pendingID) = current()
            let presented = try #require(receipt)
            let admitted = readVisit.consume(presented, current: receipt, hasPendingRead: pendingID != nil)
            try #require(admitted)
            let id = UUID()
            pendingRequestID = id
            return .init(presented: presented, requestID: id)
        }

        func finish(_ read: PassiveRecordedFileJournalPendingRead) {
            if pendingRequestID == read.authority.requestID { pendingRequestID = nil }
        }

        func select(_ next: PassiveRecordedFileJournalScope) {
            scope = next
            backendVisit = .init(projectOwnershipEpoch: backendVisit.projectOwnershipEpoch,
                chatOwnershipEpoch: backendVisit.chatOwnershipEpoch + 1)
            readVisit.invalidate()
        }
    }
}

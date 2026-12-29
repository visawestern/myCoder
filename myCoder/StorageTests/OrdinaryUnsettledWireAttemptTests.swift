import Foundation
import SQLite
import SQLite3
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Unsettled ordinary attempt header holds every mode", .serialized)
struct OrdinaryUnsettledWireAttemptTests {
    private typealias Wire = OrdinaryWireHistory

    @Test("Exact same chat holds before append, including edited source, without reading history or wire payload")
    func sameChatMetadataOnly() async throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-unsettled-header").resolvingSymlinksInPath()
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("unsettled.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let generation = try #require(db.startupReadReceipt)
        let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let first = try pair(db, storage, suffix: "a")
        let second = try pair(db, storage, suffix: "b")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        let sql = try #require(db.db)
        let plan = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + DatabaseManager.unsettledOrdinaryWireHeaderSQL,
                                                       first.owner.sessionID))
        #expect(plan.contains { row in (row.last as? String)?.contains("ordinary_wire_session") == true })

        let initial = try await metadataOnly(sql) {
            try await bridge.prepareUnsettledOrdinaryWireAttempt(sessionID: first.owner.sessionID,
                expectedDirectory: first.owner.storedDirectory, expectedGeneration: generation)
        }
        #expect(initial.scope.owner == first.owner && initial.scope.storage == storage && !initial.hasUnsettledAttempt)
        _ = try claim(db, storage, first, previous: nil, revision: 0, state: .inFlight)
        let held = try await metadataOnly(sql) {
            try await bridge.prepareUnsettledOrdinaryWireAttempt(sessionID: first.owner.sessionID,
                expectedDirectory: first.owner.storedDirectory, expectedGeneration: generation)
        }
        #expect(held.hasUnsettledAttempt)
        #expect(try metadataOnlySync(sql) {
            try bridge.hasUnsettledOrdinaryWireAttempt(owner: first.owner, expectedStorage: storage)
        })
        #expect(try metadataOnlySync(sql) {
            try bridge.hasUnsettledOrdinaryWireAttempt(owner: second.owner, expectedStorage: storage)
        } == false)
        let wrong = OrdinaryStoredHistoryOwner(sessionID: first.owner.sessionID,
            storedProjectID: second.owner.storedProjectID, storedDirectory: first.owner.storedDirectory)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try bridge.hasUnsettledOrdinaryWireAttempt(owner: wrong, expectedStorage: storage)
        }

        // A changed authored body invalidates replay but cannot make a
        // currently unresolved execution safe for another mode to bypass.
        try db.insertMessage(id: first.identity.userID, sessionId: first.owner.sessionID, role: "user", content: "Edited")
        #expect(try metadataOnlySync(sql) {
            try bridge.hasUnsettledOrdinaryWireAttempt(owner: first.owner, expectedStorage: storage)
        })
        // A different chat may independently settle while the first stays unresolved.
        _ = try claim(db, storage, second, previous: nil, revision: 0, state: .inFlight)
        _ = try claim(db, storage, second, previous: 0, revision: 1, state: .interrupted)
        #expect(try metadataOnlySync(sql) {
            try bridge.hasUnsettledOrdinaryWireAttempt(owner: second.owner, expectedStorage: storage)
        } == false)

        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) {
            try bridge.hasUnsettledOrdinaryWireAttempt(owner: first.owner, expectedStorage: storage)
        }
        let freshGeneration = try #require(db.startupReadReceipt)
        let fresh = try await bridge.prepareUnsettledOrdinaryWireAttempt(sessionID: first.owner.sessionID,
            expectedDirectory: first.owner.storedDirectory, expectedGeneration: freshGeneration)
        #expect(fresh.hasUnsettledAttempt && fresh.scope.storage != storage)
    }

    @Test("Malformed current safety header remains an explicit hold, without parsing raw payload")
    func malformedHeader() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let fixture = try pair(db, storage, suffix: "x")
        _ = try claim(db, storage, fixture, previous: nil, revision: 0, state: .inFlight)
        let sql = try #require(db.db)
        // Synthetic corruption of the header only; the installed schema and
        // original raw ledger are not changed in a real database.
        try sql.execute("PRAGMA ignore_check_constraints=ON")
        try sql.run("UPDATE ordinary_wire_ledger SET state='corrupt' WHERE assistant_id=?", fixture.identity.assistantID)
        try sql.execute("PRAGMA ignore_check_constraints=OFF")
        #expect(try db.hasUnsettledOrdinaryWireAttempt(owner: fixture.owner, expectedStorage: storage))
    }

    private struct Pair {
        let owner: OrdinaryStoredHistoryOwner
        let identity: Wire.Owner
        let proof: OrdinaryWireAuthoredProof
        let user: Wire.StampedEvent
    }

    private func pair(_ db: DatabaseManager, _ storage: LocalCommandStorageStamp, suffix: String) throws -> Pair {
        let owner = OrdinaryStoredHistoryOwner(sessionID: "chat-" + suffix,
            storedProjectID: "project-" + suffix, storedDirectory: "/synthetic-" + suffix)
        let userID = "user-" + suffix
        let assistantID = "assistant-" + suffix
        try db.insertProject(id: owner.storedProjectID, name: "Synthetic", path: owner.storedDirectory)
        try db.insertSession(id: owner.sessionID, projectId: owner.storedProjectID, title: "Synthetic", directory: owner.storedDirectory)
        try db.insertMessage(id: userID, sessionId: owner.sessionID, role: "user", content: "Authored")
        try db.insertMessage(id: assistantID, sessionId: owner.sessionID, role: "assistant", content: "", isFinished: false)
        let current = Wire.CurrentUser(sessionID: owner.sessionID, rowID: userID, content: .init("Prepared"))
        let snapshot = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage)
        let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: owner,
            expectedStorage: storage, currentUser: current,
            boundary: .persistedCurrentTurn(rawAuthoredText: "Authored", assistantID: assistantID,
                assistantPlaceholderBody: "", knownNotices: []))
        let proof = try #require(prepared.currentAuthoredProof)
        return .init(owner: owner,
            identity: .init(sessionID: owner.sessionID, userID: userID, assistantID: assistantID, attemptID: UUID()),
            proof: proof, user: .init(ordinal: 0, event: .user(current.content)))
    }

    private func claim(_ db: DatabaseManager, _ storage: LocalCommandStorageStamp, _ pair: Pair,
                       previous: Int?, revision: Int, state: Wire.TurnState) throws -> OrdinaryWireLedgerToken {
        try db.checkpointOrdinaryWireHistory(previousRevision: previous, revision: revision,
            turn: .init(owner: pair.identity, state: state, events: [pair.user]), owner: pair.owner,
            expectedStorage: storage, authoredProof: pair.proof)
    }

    private func metadataOnly<T>(_ sql: Connection, _ read: () async throws -> T) async throws -> T {
        try installReadGate(sql)
        defer { removeReadGate(sql) }
        return try await read()
    }

    private func metadataOnlySync<T>(_ sql: Connection, _ read: () throws -> T) throws -> T {
        try installReadGate(sql)
        defer { removeReadGate(sql) }
        return try read()
    }

    private func installReadGate(_ sql: Connection) throws {
        try sql.execute("PRAGMA query_only=ON")
        let status = sqlite3_set_authorizer(sql.handle, { _, operation, table, column, _, _ in
            guard operation == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table)
            if name == "messages" || name == "message_parts" { return SQLITE_DENY }
            if name == "ordinary_wire_ledger", let column,
               !["session_id", "state", "is_current"].contains(String(cString: column)) { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
    }

    private func removeReadGate(_ sql: Connection) {
        _ = sqlite3_set_authorizer(sql.handle, nil, nil)
        try? sql.execute("PRAGMA query_only=OFF") // fixture-only teardown restores normal test writes.
    }
}

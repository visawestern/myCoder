import Foundation
import SQLite
import Synchronization
import Testing
@testable import MyCoderStorage

@Suite("Asynchronous ordinary history forwarding")
struct OrdinaryStoredHistoryAsyncTests {
    @Test("Explicitly captured persisted owner survives await; failures never become empty history")
    func exactForwarding() async throws {
        let f = try Fixture()
        let snapshot = try await f.bridge.prepareOrdinaryStoredHistoryForSend(
            owner: f.owner, expectedStorage: f.storage)
        #expect(snapshot.entries.map(\.record.content) == ["Synthetic"])
        #expect(snapshot.entries.flatMap(\.parts).map(\.toolResult) == ["Exact result"])

        let wrong = OrdinaryStoredHistoryOwner(sessionID: f.owner.sessionID,
            storedProjectID: f.owner.storedProjectID, storedDirectory: f.owner.storedDirectory + "/alias")
        do {
            _ = try await f.bridge.prepareOrdinaryStoredHistoryForSend(owner: wrong, expectedStorage: f.storage)
            Issue.record("Foreign owner was not rejected")
        } catch OrdinaryStoredHistoryReadError.ownerNotFound {
            // No fallback path runs on a different owner.
        }
        f.database.disconnectForReset()
        do {
            _ = try await f.bridge.prepareOrdinaryStoredHistoryForSend(owner: f.owner, expectedStorage: f.storage)
            Issue.record("Disconnected storage looked like an empty history")
        } catch DatabaseError.notInitialized {
            // Keep the storage failure explicit.
        }
    }

    @Test("Cancellation while suspended cannot return data read for an earlier turn")
    func cancelledSnapshotNotDelivered() async throws {
        let f = try Fixture()
        let traceEntered = DispatchSemaphore(value: 0)
        let continueRead = DispatchSemaphore(value: 0)
        let observedRead = Mutex(false)
        f.sql.trace { statement in
            guard statement.contains("CROSS JOIN message_parts") else { return }
            let firstRead = observedRead.withLock { seen in
                guard !seen else { return false }
                seen = true
                return true
            }
            guard firstRead else { return }
            traceEntered.signal()
            // Bound the fixture's wait even if the test caller is canceled.
            _ = continueRead.wait(timeout: .now() + 5)
        }
        defer { f.sql.trace(nil) }
        let bridge = f.bridge, owner = f.owner, storage = f.storage
        let read = Task {
            try await bridge.prepareOrdinaryStoredHistoryForSend(owner: owner, expectedStorage: storage)
        }
        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: traceEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        read.cancel()
        continueRead.signal()
        #expect(entered && observedRead.withLock { $0 })
        do {
            _ = try await read.value
            Issue.record("A canceled caller received a persisted history snapshot")
        } catch is CancellationError {
            // The shared connection was not interrupted or disconnected.
        }
        let retry = try await f.bridge.prepareOrdinaryStoredHistoryForSend(owner: f.owner, expectedStorage: f.storage)
        #expect(retry.entries.count == 1)
    }

    private struct Fixture {
        let database: DatabaseManager
        let sql: Connection
        let bridge: DatabaseBridge
        let storage: LocalCommandStorageStamp
        let owner = OrdinaryStoredHistoryOwner(sessionID: "synthetic",
            storedProjectID: "fixture", storedDirectory: "/synthetic-history-bridge")

        init() throws {
            let database = DatabaseManager.createInMemory()
            try #require(database.isInMemory && database.dbPath == ":memory:")
            self.database = database
            sql = try #require(database.db)
            bridge = DatabaseBridge(db: database,
                                    projectHomeDirectory: URL(fileURLWithPath: owner.storedDirectory))
            let generation = try #require(database.startupReadReceipt)
            storage = try #require(database.localCommandStorageStamp(expectedGeneration: generation))
            try database.insertProject(id: owner.storedProjectID, name: "Fixture", path: owner.storedDirectory)
            try database.insertSession(id: owner.sessionID, projectId: owner.storedProjectID,
                                       title: "Fixture", directory: owner.storedDirectory)
            try database.insertMessage(id: "assistant", sessionId: owner.sessionID,
                                       role: "assistant", content: "Synthetic")
            try database.insertMessagePart(id: "tool", messageId: "assistant", type: "tool_call",
                                            toolName: "inspect", toolResult: "Exact result", sequenceOrder: 0)
            try sql.execute("PRAGMA query_only = ON")
        }
    }
}

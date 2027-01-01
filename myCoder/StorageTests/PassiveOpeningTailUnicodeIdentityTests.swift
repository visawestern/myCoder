import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
import MyCoderCore
import MyCoderStorage

/// Real SQLite byte-distinct primary keys may compare equal as Swift Strings.
/// Never authorize passive hiding from this ambiguous canonical ID space.
@Suite("Passive opening witness exact Unicode identity")
struct PassiveOpeningTailUnicodeIdentityTests {
    @Test("Canonically equivalent SQLite IDs retain ordinary rows but deny hiding witness")
    func equivalentDistinctIDsFailClosed() throws {
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        let root = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("opening-identity-\(UUID())")
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        let session = "synthetic-byte-owner"
        let nfc = "caf\u{00e9}"
        let nfd = "cafe\u{0301}"
        let firstBytes = Array(nfc.utf8)
        let secondBytes = Array(nfd.utf8)
        // This is the actual collision between SQLite's BINARY identity
        // and Swift String equality, not two ordinary unique Swift keys.
        #expect(nfc == nfd)
        #expect(firstBytes != secondBytes)
        #expect(Set([nfc, nfd]).count == 1)
        try database.insertProject(id: "synthetic", name: "Fixture", path: root.path)
        try database.insertSession(id: session, projectId: "synthetic", title: "Fixture", directory: root.path)
        try database.insertMessage(id: nfc, sessionId: session, role: "user", content: "First raw row")
        try database.insertMessage(id: nfd, sessionId: session, role: "assistant", content: "Second raw row")
        let connection = try #require(database.db)
        try connection.execute("UPDATE messages SET created_at = 42")
        #expect(try database.countMessages(sessionId: session) == 2)

        let ordinary = bridge.loadMessageTail(sessionId: session, take: 60)
        let observed = bridge.loadPassiveOpeningTail(sessionId: session, take: 60)
        let ordinaryBytes = ordinary.map { Array($0.id.utf8) }
        let observedBytes = observed.messages.map { Array($0.id.utf8) }
        #expect(ordinaryBytes == [firstBytes, secondBytes])
        #expect(observedBytes == ordinaryBytes)
        #expect(observed.messages.map(\.content) == ordinary.map(\.content))
        #expect(observed.messages.map(\.role) == ordinary.map(\.role))
        #expect(observed.witness == nil)

        // The database and witness path are otherwise healthy: the same
        // bounded SELECT with one exact key emits a real positional proof.
        let single = bridge.loadPassiveOpeningTail(sessionId: session, take: 1)
        let witness = try #require(single.witness)
        #expect(single.messages.map { Array($0.id.utf8) } == [secondBytes])
        #expect(witness.positions.map { Array($0.id.utf8) } == [secondBytes])
        #expect(witness.positions.first?.createdAt == 42)
        #expect(witness.databaseGeneration == database.startupReadReceipt)
        #expect(try database.countMessages(sessionId: session) == 2)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
